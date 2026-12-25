# The checks of the browse side: the lists of the four catalogue tabs, the
# selection with the state and the route, the links with back and forward,
# the message of a bad link, the search with its counts, the colour table,
# and the token detail. The widget paths come from paths.tcl.

namespace eval browse {}

# One key to the focus widget.
proc browse::key {keysym {state 0}} {
    ztk::inject . key $keysym -state $state
}

# Runs the timers of the lists and the search (the test clock is virtual).
proc browse::settle {} {
    after 400 {set ::browse::done 1}
    vwait ::browse::done
    update
}

# Puts TEXT in the search with keys.
proc browse::search {text} {
    focus $paths::search
    update
    $paths::search delete 0 end
    ztk::inject . text $text
    settle
}

proc browse::clear {} {
    $paths::search delete 0 end
    settle
}

proc browse::start {} {
    clear
    symbology::history::open #symbols/ACHARE02
    symbology::browse::focus
    settle
}

wm geometry . 1280x800
update

# ---- the keyboard reaches each item --------------------------------------------

# Goes through the list of the current tab with one key, and gives the IDs
# that the state had after each move and its delay.
proc browse::walk {keysym n} {
    set seen {}
    for {set i 0} {$i < $n} {incr i} {
        # Space ends the delay of the selection.
        key space
        dict set seen [symbology::state::get item] 1
        key $keysym
    }
    return [dict keys $seen]
}

test browse-1.1 {the keyboard alone reaches 725 symbols, 65 line styles, 25 patterns, and 67 colours} -body {
    browse::start
    set out {}
    foreach {tab kind keysym n} {
        symbols symbol Right 725 lines linestyle Down 65
        patterns pattern Right 25 colours color Down 67
    } {
        if {$tab ne "symbols"} {
            # The next tab: the focus stays in the list.
            browse::key braceright 1
            update
        }
        set seen [browse::walk $keysym $n]
        set want [lmap d [engine::list $kind] {dict get $d id}]
        lappend out [symbology::state::get tab] [llength $seen] [expr {[lsort $seen] eq [lsort $want]}]
    }
    set out
} -cleanup browse::start -result {symbols 725 1 lines 65 1 patterns 25 1 colours 67 1}

test browse-1.2 {Up goes through the list back to its first item} -body {
    symbology::history::open #lines
    symbology::browse::focus
    browse::key End $harness::primary
    browse::key space
    set last [symbology::state::get item]
    set seen [browse::walk Up 65]
    list [expr {$last eq [dict get [lindex [engine::list linestyle] end] id]}] [llength $seen] \
        [symbology::state::get item]
} -cleanup browse::start -result {1 65 ACHARE51}

test browse-1.3 {type-ahead in each list: letters and digits stay in the list} -setup {
    harness::hold symbology::grid symbology::colours
} -body {
    set out {}
    foreach {tab text} {symbols BOYCAN3 lines NAVARE patterns DIA colours DEPDW} {
        symbology::shell::tab $tab
        symbology::browse::focus
        update
        browse::settle
        # The buffer starts again after a pause of 700 ms.
        harness::pause 701
        foreach c [split $text {}] {browse::key $c}
        browse::settle
        lappend out [symbology::state::get tab] [symbology::state::get item]
    }
    set out
} -cleanup {
    harness::release
    browse::start
} -match glob -result {symbols BOYCAN30 lines NAVARE* patterns DIA* colours DEPDW}

test browse-1.4 {Enter goes to the detail, and Escape goes back to the same item} -body {
    set out {}
    foreach tab {symbols lines patterns colours} {
        symbology::shell::tab $tab
        symbology::browse::focus
        update
        browse::key Down
        browse::key Return
        update
        set id [symbology::state::get item]
        lappend out [string match $paths::detail.* [focus]] [expr {[$paths::detailid cget -text] eq $id}]
        browse::key Escape
        update
        lappend out [string match $paths::browse.* [focus]] [expr {[symbology::state::get item] eq $id}]
    }
    lsort -unique $out
} -cleanup browse::start -result 1

test browse-1.5 {Primary+C copies the ID} -body {
    symbology::history::open #symbols/BOYCAN01
    symbology::browse::focus
    update
    browse::key c $harness::primary
    update
    list [clipboard get] [$paths::statustext cget -text]
} -cleanup browse::start -result {BOYCAN01 {Copied BOYCAN01.}}

# ---- the selection, the state, and the route -------------------------------------

test browse-2.1 {a move in the list sets the state, the route, and the head of the detail after the delay} -body {
    browse::key Right
    update
    set before [symbology::state::get item]
    browse::settle
    list $before [symbology::state::get item] [app::route] [$paths::detailid cget -text] \
        [$paths::detaildesc cget -text]
} -cleanup browse::start -result {ACHARE02 ACHARE03 #symbols/ACHARE03 ACHARE03 {anchorage area as a point for reported anchorages}}

test browse-2.2 {a route opens its item in each tab} -body {
    set out {}
    foreach {route list} {
        #symbols/BOYCAN01 symbols #lines/navare51 lines
        #patterns/DIAMOND1?palette=night&ground=DEPIT&page=charts&case=2 patterns
        #colours/chred colours
    } {
        symbology::history::open $route
        update
        lappend out [symbology::state::get route] [symbology::browse::Run $list selection]
    }
    set out
} -cleanup browse::start -result [list #symbols/BOYCAN01 BOYCAN01 #lines/NAVARE51 NAVARE51\
    #patterns/DIAMOND1?palette=night&ground=DEPIT&page=charts&case=2 DIAMOND1 #colours/CHRED CHRED]

test browse-2.3 {a route sets the page of the detail, and a page change goes to the route} -body {
    symbology::history::open #symbols/BOYCAN01?page=data
    update
    set out [winfo name [$paths::pages select]]
    $paths::pages select 1
    update
    lappend out [symbology::state::get route]
} -cleanup browse::start -result {data #symbols/BOYCAN01?page=grounds}

test browse-2.4 {--route opens the item at the start, with its tile in view and in focus, in each tab} -body {
    set out {}
    foreach route {#symbols/WRECKS05 #lines/navare51?palette=dusk #patterns/VEGATN03 #colours/DEPVS} {
        lassign [app::test::run [harness::dir]/fixtures/shell-start.tcl --route $route] code out1
        regexp {start=(.*)} $out1 -> start
        lappend out $code [dict get $start route] [dict get $start list] [dict get $start inview] \
            [dict get $start errors]
    }
    set out
} -result [list 0 #symbols/WRECKS05 WRECKS05 1 0 0 #lines/NAVARE51?palette=dusk NAVARE51 1 0\
    0 #patterns/VEGATN03 VEGATN03 1 0 0 #colours/DEPVS DEPVS 1 0]

test browse-2.5 {each tab keeps its own item} -body {
    symbology::history::open #symbols/BOYCAN01
    symbology::history::open #patterns/DIAMOND1
    symbology::shell::tab symbols
    update
    set a [symbology::state::get item]
    symbology::shell::tab patterns
    list $a [symbology::state::get item]
} -cleanup browse::start -result {BOYCAN01 DIAMOND1}

test browse-2.6 {a palette change draws the lists in the new palette and keeps the item} -body {
    symbology::history::open #symbols/BOYCAN01
    symbology::state::set palette night
    browse::settle
    list [symbology::browse::Run symbols palette] [symbology::state::get item] [app::route]
} -cleanup browse::start -result {night BOYCAN01 #symbols/BOYCAN01?palette=night}

# ---- back and forward --------------------------------------------------------------

test browse-3.1 {Alt+Left and Alt+Right go through the items, across the tabs} -body {
    symbology::history::open #symbols/BOYCAN01
    symbology::history::entries
    symbology::history::open #lines/NAVARE51
    symbology::history::entries
    symbology::history::open #colours/CHRED
    symbology::history::entries
    set out {}
    foreach k {Left Left Right Right} {
        browse::key $k $harness::alt
        update
        lappend out [app::route]
    }
    set out
} -cleanup browse::start -result [list #lines/NAVARE51 #symbols/BOYCAN01 #lines/NAVARE51 #colours/CHRED]

test browse-3.2 {a palette change makes no new entry, and a new item after back ends the forward list} -body {
    symbology::history::open #symbols/BOYCAN01
    set n [llength [lindex [symbology::history::entries] 1]]
    symbology::state::set palette dusk
    set same [expr {[llength [lindex [symbology::history::entries] 1]] == $n}]
    symbology::history::open #symbols/BOYCAN30
    symbology::history::entries
    symbology::history::back
    set back [app::route]
    symbology::history::open #symbols/ACHARE03
    lassign [symbology::history::entries] i entries
    list $same $back [expr {$i == [llength $entries] - 1}] [symbology::history::forward] \
        {*}[lrange $entries end-1 end]
} -cleanup browse::start -result {1 #symbols/BOYCAN01?palette=dusk 1 0 #symbols/BOYCAN01?palette=dusk #symbols/ACHARE03}

# ---- a bad link ----------------------------------------------------------------------

test browse-4.1 {an unknown ID selects the first item, and the bar gives the close IDs} -body {
    symbology::history::open #symbols/BOYCANXX
    update
    set ids [lmap i {0 1 2} {$paths::notice.id$i cget -text}]
    set out [list [winfo ismapped $paths::notice] [$paths::notice.text cget -text] \
        [symbology::state::get item] [dict get [ztk::accessible $paths::notice.text] -role]]
    set first [lindex $ids 0]
    focus $paths::notice.id0
    update
    browse::key space
    update
    lappend out [string match BOYCAN* $first] [expr {[symbology::state::get item] eq $first}] \
        [winfo ismapped $paths::notice]
} -cleanup browse::start -result {1 {No symbol BOYCANXX. Close IDs:} ACHARE02 alert 1 1 0}

test browse-4.2 {a malformed link gives a message and no error} -body {
    set out {}
    foreach text {#symbols/%E0%A4%A #nosuch/X {#symbols/BOYCAN01?palette=pink} #patterns/%FF {} #} {
        symbology::history::open $text
        update
        lappend out [symbology::state::get tab] [symbology::state::get item] \
            [winfo ismapped $paths::notice]
        symbology::history::notice ""
    }
    lappend out $symbology::errors
} -cleanup browse::start -result {symbols ACHARE02 1 symbols ACHARE02 1 symbols BOYCAN01 1\
    patterns DIAMOND1 1 symbols BOYCAN01 0 symbols BOYCAN01 0 {}}

test browse-4.3 {the bar closes when the user goes to another item} -body {
    symbology::history::open #symbols/NOPE
    symbology::browse::focus
    browse::settle
    set out [winfo ismapped $paths::notice]
    browse::key Right
    browse::settle
    lappend out [winfo ismapped $paths::notice]
} -cleanup browse::start -result {1 0}

# The mapped widgets of the frame F that go past its box.
proc browse::cut {f} {
    set bad {}
    foreach c [winfo children $f] {
        if {![winfo ismapped $c]} continue
        set x [expr {[winfo rootx $c] - [winfo rootx $f]}]
        set y [expr {[winfo rooty $c] - [winfo rooty $f]}]
        if {$x < 0 || $y < 0 || $x + [winfo width $c] > [winfo width $f]
                || $y + [winfo height $c] > [winfo height $f]
                || ([winfo class $c] eq "TLabel" && [winfo height $c] < [winfo reqheight $c])} {
            lappend bad $c
        }
    }
    return $bad
}

test browse-4.5 {the message bar and the line of the search show all of their parts, at each width} -body {
    set bad {}
    foreach size {1280x800 800x800 390x844} {
        wm geometry . $size
        update
        foreach text {#symbols/BOYCANXX #symbols/NOPE #symbols/BOYCANXX?palette=pink&foo=1&case=0 #lines/NAVAREXX} {
            symbology::history::open $text
            browse::settle
            lappend bad {*}[browse::cut $paths::notice]
        }
        symbology::history::notice ""
        foreach text {buoy zzz navare boycan} {
            browse::search $text
            lappend bad {*}[browse::cut $paths::found]
        }
        browse::clear
    }
    set bad
} -cleanup {
    wm geometry . 1280x800
    update
    browse::start
} -result {}

test browse-4.4 {Copy link gives a route that opens the same view} -body {
    symbology::history::open #lines/NAVARE51?palette=night&ground=LANDA&page=data
    browse::key l $harness::primary
    update
    set link [clipboard get]
    set before [symbology::state]
    symbology::history::open #symbols/ACHARE02
    symbology::history::open $link
    set after [symbology::state]
    list $link [expr {[dict remove $before status focus] eq [dict remove $after status focus]}]
} -cleanup browse::start -result [list #lines/NAVARE51?palette=night&ground=LANDA&page=data 1]

# ---- the search -------------------------------------------------------------------------

test browse-5.1 {slash, a text, and Down: the counts, and the first match has the focus} -body {
    browse::key slash
    update
    set f [focus]
    ztk::inject . text boyc
    browse::settle
    set n [llength $symbology::grid::S([paths::list symbols],order)]
    set text [$paths::found.text cget -text]
    set status [$paths::statustext cget -text]
    browse::key Down
    update
    set id [symbology::state::get item]
    list [expr {$f eq $paths::search}] [string match "$n symbols match \"boyc\". ACHARE02 is not one of them." $text] \
        [string match "$n symbols match \"boyc\". *Also * line styles, * patterns, * colours." $status] \
        [string match BOYC* $id] [expr {[focus] eq [paths::tile symbols $id]}]
} -cleanup browse::start -result {1 1 1 1 1}

test browse-5.2 {the ID match comes before a description match, and Enter goes to it} -body {
    browse::search anchor
    set order $symbology::grid::S([paths::list symbols],order)
    browse::search ACHBRT07
    browse::key Return
    update
    list [expr {[llength $order] > 1}] [symbology::state::get item] [string match *ACHBRT07 [focus]]
} -cleanup browse::start -result {1 ACHBRT07 1}

test browse-5.3 {letters, digits, and the global keys type in the search as text} -body {
    set tab [symbology::state::get tab]
    focus $paths::search
    update
    $paths::search delete 0 end
    foreach {k s} {b 0 1 0 braceright 1 bracketleft 0 backslash 0 question 1 slash 0} {browse::key $k $s}
    update
    list [$paths::search get] [expr {[symbology::state::get tab] eq $tab}] \
        [winfo exists $paths::helpsheet] [winfo ismapped $paths::browse]
} -cleanup browse::start -result [list "b1\}\[\\?/" 1 0 1]

test browse-5.4 {no match: one message, the detail shows no item, and the item comes back} -body {
    symbology::history::open #symbols/BOYCAN01
    browse::search xyzzy
    set out [list [$paths::found.text cget -text] [$paths::detailid cget -text] \
        [winfo ismapped $paths::pages] [$paths::detailnote cget -text] [symbology::state::get item] \
        [expr {[winfo width $paths::found] == [winfo width $paths::browse]}]]
    browse::key Escape
    browse::settle
    lappend out [$paths::search get] [focus] [$paths::detailid cget -text] \
        [winfo ismapped $paths::pages] [winfo ismapped $paths::found]
    browse::key Escape
    update
    lappend out [focus]
} -cleanup browse::start -result [list {No symbol matches "xyzzy".} {No item matches} 0 \
    {Clear the search to see BOYCAN01 again.} BOYCAN01 1 {} .hdr.search BOYCAN01 1 0 .body.browse.grid.t_BOYCAN01]

test browse-5.5 {the count of an other tab opens that tab with the same search} -body {
    browse::search navare
    set n [$paths::found.lines cget -text]
    focus $paths::found.lines
    update
    browse::key space
    update
    list [regexp {^[1-9][0-9]* line styles?$} $n] [symbology::state::get tab] [$paths::search get] \
        [string match "[lindex $n 0] line style* \"navare\".*" [$paths::found.text cget -text]] \
        [string match $paths::browse.lines.* [focus]]
} -cleanup browse::start -result {1 lines navare 1 1}

test browse-5.6 {a colour by its token, hex, and RGB, in the palette of the table} -body {
    symbology::shell::tab colours
    set hex [dict get [symbology::browse::item colours DEPDW] day]
    set out {}
    foreach q [list DEPDW $hex [string range $hex 1 end] [symbology::colours::rgb $hex]] {
        browse::search $q
        lappend out [expr {"DEPDW" in $symbology::colours::S([paths::list colours],order)}]
    }
    set out
} -cleanup browse::start -result {1 1 1 1}

test browse-5.7 {a link to an item that the search hides ends the search} -body {
    browse::search boycan
    symbology::history::open #symbols/ACHARE03
    update
    list [$paths::search get] [symbology::state::get item] [winfo ismapped $paths::found]
} -cleanup browse::start -result {{} ACHARE03 0}

test browse-5.8 {the search says when the selected item is not a match} -body {
    symbology::history::open #symbols/ACHARE02
    browse::search boycan
    set a [$paths::found.text cget -text]
    browse::key Down
    update
    list [string match "*\"boycan\". ACHARE02 is not one of them." $a] \
        [string match "* symbols match \"boycan\"." [$paths::found.text cget -text]]
} -cleanup browse::start -result {1 1}

# ---- the colours ---------------------------------------------------------------------------

test browse-6.1 {the table has the hex and the RGB of the palette} -body {
    symbology::history::open #colours/DEPVS
    set t [paths::list colours]
    set out {}
    foreach p {day night} {
        symbology::state::set palette $p
        set hex [dict get [symbology::browse::item colours DEPVS] $p]
        lappend out [expr {[$t set DEPVS hex] eq $hex}] \
            [expr {[$t set DEPVS rgb] eq [symbology::colours::rgb $hex]}] \
            [expr {[[$t item DEPVS -image] get 20 9] eq [split [string map {{ } {}} [symbology::colours::rgb $hex]] ,]}]
    }
    set out
} -cleanup browse::start -result {1 1 1 1 1 1}

test browse-6.2 {the detail of a token has the three palettes, in place of the pages} -body {
    symbology::history::open #colours/DEPVS?palette=dusk
    update
    set d [symbology::browse::item colours DEPVS]
    set out [list [winfo ismapped $paths::token] [winfo ismapped $paths::pages]]
    foreach p {day dusk night} {
        set hex [dict get $d $p]
        lappend out [expr {[$paths::token.$p.hex cget -text] eq $hex}] \
            [expr {[$paths::token.$p.swatch.in.fill cget -background] eq $hex}] \
            [expr {[$paths::token.$p.rgb cget -text] eq [symbology::colours::rgb $hex]}]
    }
    lappend out [ztk::class $paths::token.dusk]
    symbology::shell::tab symbols
    update
    lappend out [winfo ismapped $paths::token] [winfo ismapped $paths::pages]
} -cleanup browse::start -result {1 0 1 1 1 1 1 1 1 1 1 {card current} 0 1}

test browse-6.3 {a hex button copies the hex} -body {
    symbology::history::open #colours/DEPVS
    update
    focus $paths::token.night.hex
    update
    browse::key space
    update
    expr {[clipboard get] eq [dict get [symbology::browse::item colours DEPVS] night]}
} -cleanup browse::start -result 1

test browse-6.4 {each night swatch has a frame that shows on the dark chrome} -body {
    symbology::shell::scheme dark
    symbology::history::open #colours/DEPDW?palette=night
    update
    set t [paths::list colours]
    set page [dict get [symbology::theme colors dark] --bg]
    set weak {}
    foreach id [$t children {}] {
        # The outer line on the chrome.
        if {[symbology::theme contrast [[$t item $id -image] get 0 0] $page] < 2} {lappend weak $id}
    }
    set weak
} -cleanup {
    symbology::shell::scheme system
    browse::start
} -result {}

# ---- the size of the two sides ------------------------------------------------------------

test browse-7.1 {the detail is wider than the list in each tab, at each window width with two panes} -body {
    set bad {}
    foreach w {1280 1100 1024 900 800} {
        wm geometry . ${w}x800
        update
        foreach tab {symbols lines patterns colours lab inspector} {
            symbology::shell::tab $tab
            update
            if {[winfo width $paths::detail] <= [winfo width $paths::browse]} {lappend bad "$w $tab"}
        }
        browse::search navare
        if {[winfo width $paths::detail] <= [winfo width $paths::browse]} {lappend bad "$w search"}
        browse::clear
    }
    set bad
} -cleanup {
    wm geometry . 1280x800
    update
    browse::start
} -result {}

test browse-7.2 {at 390 px each list has the full width, and Enter keeps the focus in the list} -body {
    wm geometry . 390x844
    update
    set out {}
    foreach tab {symbols lines patterns colours} {
        symbology::shell::tab $tab
        symbology::browse::focus
        update
        browse::key Return
        update
        set w [paths::list $tab]
        lappend out [winfo width $w] [string match $w* [focus]]
    }
    lappend out [expr {[lindex [symbology::grid::Shape [paths::list symbols]] 0] >= 2}]
} -cleanup {
    wm geometry . 1280x800
    update
    browse::start
} -result {390 1 390 1 390 1 390 1 1}

test browse-9.1 {no background error} -body {
    harness::restore
    set symbology::errors
} -result {}
