# The checks of the shell: the header, the six mode tabs, the browse pane,
# the splitter, the detail pane, the status bar, light and dark, and the
# narrow layout. The widget paths come from paths.tcl.

set fixtures [harness::dir]/fixtures

namespace eval shell {}
# The first item of each tab, also after the tests of another file.
harness::restore

# The size of the window, in logical pixels.
proc shell::size {w h} {
    wm geometry . ${w}x$h
    update
}

# One key, sent to the window with the focus on W.
proc shell::key {w keysym {state 0}} {
    focus $w
    update
    ztk::inject . key $keysym -state $state
    update
}

# The share of the detail pane of the body width.
proc shell::share {} {
    expr {double([winfo width $paths::detail]) / [winfo width $paths::body]}
}

# The splitter back at its default, saved.
proc shell::resetSplit {} {
    symbology::splitter::User $paths::split reset
    update
}

# A colour of ztk::debug style (#rrggbbaa) as #rrggbb, or "" when it has
# no fill.
proc shell::rgb {c} {
    if {[string range $c 7 8] eq "00"} {return ""}
    return [string range $c 0 6]
}

# The text colour of W and the fill behind it: its own, else the fill of
# the first parent that has one.
proc shell::pair {w} {
    set fg [rgb [dict get [ztk::debug style $w] color]]
    set p $w
    while {[set bg [rgb [dict get [ztk::debug style $p] background]]] eq ""} {
        set p [winfo parent $p]
        if {$p eq ""} {return [list $fg #ffffff]}
    }
    list $fg $bg
}

# The mapped children of W that overlap a sibling or go past the box of W.
proc shell::overlaps {w} {
    set bad {}
    set kids {}
    foreach c [winfo children $w] {
        if {[winfo ismapped $c] && [winfo toplevel $c] eq "." && [winfo class $c] ne "Menu"} {
            lappend kids $c
        }
    }
    # The items of a list that scrolls go past its box, and its box clips
    # them.
    set scrolls [regexp {(symgrid|symrows|token)} [ztk::class $w]]
    foreach c $kids {
        set x [winfo x $c]
        set y [winfo y $c]
        set r [expr {$x + [winfo width $c]}]
        set b [expr {$y + [winfo height $c]}]
        if {!$scrolls && ($x < 0 || $y < 0 || $r > [winfo width $w] || $b > [winfo height $w])} {
            lappend bad "$c is outside $w"
        }
        foreach o $kids {
            if {$o eq $c || [string compare $o $c] < 0} continue
            set ox [winfo x $o]
            set oy [winfo y $o]
            set or [expr {$ox + [winfo width $o]}]
            set ob [expr {$oy + [winfo height $o]}]
            if {$x < $or && $ox < $r && $y < $ob && $oy < $b} {
                lappend bad "$c overlaps $o"
            }
        }
        lappend bad {*}[overlaps $c]
    }
    return $bad
}

shell::size 1280 800

# ---- the header ---------------------------------------------------------------

# The shortcuts with Primary fail on macOS (tile57#98): these tests skip
# there, so that a new failure still stops a land of the app.
testConstraint notMac98 [expr {$::tcl_platform(os) ne "Darwin" && [tk windowingsystem] ne "aqua"}]

test shell-1.1 {the header has the name and the version badge} -body {
    list [$paths::name cget -text] [winfo class $paths::version] \
        [expr {[string match *dev* [engine::version]] ? [$paths::version cget -text] eq "dev" : 1}] \
        [ztk::tooltip $paths::version]
} -result [list "tile57 symbology" Badge 1 "tile57 [engine::version]"]

test shell-1.2 {the six mode tabs, with the counts on the four catalogue tabs} -body {
    lmap t [$paths::tabs tabs] {$paths::tabs tab $t -text}
} -result {{Symbols 725} {Line styles 65} {Patterns 25} {Colours 67} Lab Inspector}

test shell-1.3 {the tab names are the heads of the route} -body {
    lmap t [$paths::tabs tabs] {winfo name $t}
} -result $symbology::route::heads

test shell-1.4 {the search, the palette, and the disabled mariner button, and the help button} -body {
    list [winfo class $paths::search] \
        [lmap p {day dusk night} {[paths::palette $p] cget -text}] \
        [$paths::mariner instate disabled] [$paths::help instate disabled]
} -result {TEntry {Day Dusk Night} 1 0}

test shell-1.5 {the header is one row at 1280 px} -body {
    set ys {}
    foreach w [list $paths::name $paths::tabs $paths::search [paths::palette day] $paths::help] {
        lappend ys [expr {[winfo rooty $w] + [winfo height $w] / 2}]
    }
    expr {[tcl::mathfunc::max {*}$ys] - [tcl::mathfunc::min {*}$ys] < 12}
} -result 1

test shell-1.5b {the header has a button for the light and the dark look} -body {
    symbology::shell::scheme light
    update
    set out [list [$paths::theme cget -text]]
    $paths::theme invoke
    update
    lappend out [app::theme] [$paths::theme cget -text] [app::prefs get theme.choice]
    $paths::theme invoke
    update
    lappend out [app::theme] [$paths::theme cget -text]
} -cleanup {
    symbology::shell::scheme system
    update
} -result {Dark dark Light dark light Dark}

test shell-1.6 {the desktop has View > System, Light, Dark} -body {
    set out {}
    for {set i 0} {$i <= [$paths::view index end]} {incr i} {
        lappend out [$paths::view entrycget $i -label]
    }
    set out
} -result {{Theme: System} {Theme: Light} {Theme: Dark}}

# ---- the body -----------------------------------------------------------------

test shell-2.1 {the detail is 60 to 65 % of the body at 1280x800} -body {
    set s [shell::share]
    list [expr {$s >= 0.60 && $s <= 0.65}] [winfo width $paths::body]
} -result {1 1280}

# The headless screen of this run is 1280x800, so a second process has
# the larger window.
test shell-2.2 {the detail is 60 to 65 % of the body at 1920x1080} -body {
    lassign [app::test::run $fixtures/shell-start.tcl --size 1920x1080] code out
    regexp {start=(.*)} $out -> start
    set s [dict get $start detail]
    list $code [expr {$s >= 0.60 && $s <= 0.65}] [dict get $start width]
} -result {0 1 1920}

test shell-2.3 {the browse pane, the splitter, and the detail are one row} -body {
    set b [winfo x $paths::browse]
    set s [winfo x $paths::split]
    set d [winfo x $paths::detail]
    list [expr {$b < $s && $s < $d}] \
        [expr {$b + [winfo width $paths::browse] == $s}] \
        [expr {$s + [winfo width $paths::split] == $d}] \
        [expr {$d + [winfo width $paths::detail] == [winfo width $paths::body]}]
} -result {1 1 1 1}

test shell-2.4 {each tab has a list in place of the calm line, and each empty page has one line} -body {
    set out {}
    foreach tab {inspector symbols} {
        symbology::shell::tab $tab
        update
        lappend out [winfo ismapped $paths::browsenote]
    }
    lappend out [expr {[$paths::browsenote cget -text] ne ""}] \
        [expr {[[paths::page drawing].empty.note cget -text] ne ""}] \
        [$paths::detailid cget -text]
} -result {0 0 1 1 ACHARE02}

test shell-2.5 {the detail has the pages Drawing, Grounds, Real charts, and Data} -body {
    lmap t [$paths::pages tabs] {$paths::pages tab $t -text}
} -result {Drawing Grounds {Real charts} Data}

test shell-2.6 {the debug drawer is closed in a catalogue tab, and F8 opens it} -body {
    set out [winfo ismapped $paths::drawer]
    shell::key $paths::split F8
    lappend out [winfo ismapped $paths::drawer]
    shell::key $paths::split F8
    lappend out [winfo ismapped $paths::drawer]
} -result {0 1 0}

test shell-2.7 {the Lab shows the feature editor in place of the pages, with the drawer closed} -body {
    symbology::shell::tab lab
    update
    list [winfo ismapped $paths::pages] [winfo ismapped $paths::lab] \
        [winfo ismapped $paths::drawer]
} -cleanup {
    symbology::shell::tab symbols
    update
} -result {0 1 0}

test shell-2.8 {backslash gives the detail the body, and Escape gives the list back} -body {
    set out {}
    shell::key $paths::split backslash
    lappend out [winfo ismapped $paths::browse] [winfo width $paths::detail]
    shell::key $paths::pages Escape
    lappend out [winfo ismapped $paths::browse] [expr {abs([shell::share] - 0.62) < 0.005}]
} -result {0 1280 1 1}

# ---- the splitter -------------------------------------------------------------

test shell-3.1 {the splitter is a focusable separator with a name and the percent} -body {
    set a [ztk::accessible $paths::split]
    list [winfo class $paths::split] [$paths::split cget -takefocus] \
        [dict get $a -role] [dict get $a -name] [dict get $a -description]
} -result {Frame 1 separator {Resize the list and the detail} {The detail has 62 % of the width.}}

test shell-3.2 {Left and Right move the splitter by 5 %} -body {
    set out {}
    shell::key $paths::split Left
    lappend out [symbology::splitter::ratio $paths::split] [format %.2f [shell::share]]
    shell::key $paths::split Right
    shell::key $paths::split Right
    lappend out [symbology::splitter::ratio $paths::split] [format %.2f [shell::share]]
} -cleanup shell::resetSplit -result {0.67 0.67 0.57 0.57}

test shell-3.3 {Home and End go to the limits} -body {
    set out {}
    shell::key $paths::split Home
    lappend out [winfo width $paths::browse]
    shell::key $paths::split End
    lappend out [winfo width $paths::detail]
} -cleanup shell::resetSplit -result {280 440}

test shell-3.4 {Return and Primary+0 reset the splitter to 62 %} -constraints notMac98 -body {
    set out {}
    shell::key $paths::split End
    shell::key $paths::split Return
    lappend out [symbology::splitter::ratio $paths::split]
    shell::key $paths::split Home
    shell::key $paths::split 0 4
    lappend out [symbology::splitter::ratio $paths::split]
    lappend out [dict get [ztk::accessible $paths::split] -description]
} -cleanup shell::resetSplit -result {0.62 0.62 {The detail has 62 % of the width.}}

test shell-3.5 {a key change of the splitter is saved and goes to the state} -body {
    shell::key $paths::split Left
    list [app::prefs get layout.split] [symbology::state::get divider]
} -cleanup shell::resetSplit -result {0.67 67}

test shell-3.6 {a drag moves the splitter, and a second process starts with the saved share} -body {
    set x [expr {[winfo rootx $paths::split] + 4}]
    set y [expr {[winfo rooty $paths::split] + 100}]
    set before [winfo width $paths::detail]
    ztk::inject . motion $x $y
    ztk::inject . press 1 $x $y
    ztk::inject . motion [expr {$x - 60}] $y -state 256
    ztk::inject . motion [expr {$x - 128}] $y -state 256
    ztk::inject . release 1 [expr {$x - 128}] $y -state 256
    update
    set moved [expr {[winfo width $paths::detail] - $before}]
    set saved [app::prefs get layout.split]
    lassign [app::test::run $fixtures/shell-start.tcl] code out
    regexp {start=(.*)} $out -> start
    list $moved [expr {abs($saved - ($before + 128.0) / 1280) < 0.002}] $code \
        [expr {[dict get $start ratio] == $saved}] \
        [expr {abs([dict get $start detail] - $saved) < 0.002}]
} -cleanup shell::resetSplit -result {128 1 0 1 1}

test shell-3.7 {a double click resets the splitter} -body {
    shell::key $paths::split End
    set x [expr {[winfo rootx $paths::split] + 4}]
    set y [expr {[winfo rooty $paths::split] + 100}]
    ztk::inject . motion $x $y
    ztk::inject . press 1 $x $y
    ztk::inject . release 1 $x $y
    ztk::inject . press 1 $x $y
    ztk::inject . release 1 $x $y
    update
    symbology::splitter::ratio $paths::split
} -cleanup shell::resetSplit -result 0.62

test shell-3.8 {the limits hold at a small width} -body {
    shell::size 800 600
    shell::key $paths::split Left
    shell::key $paths::split Left
    shell::key $paths::split Left
    list [winfo width $paths::browse] [expr {[winfo width $paths::detail] >= 440}]
} -cleanup {
    shell::resetSplit
    shell::size 1280 800
} -result {280 1}

# ---- the keys -----------------------------------------------------------------

test shell-4.1 {Tab reaches each part of the header, the list as one stop, the splitter, the detail, and the status, each with a focus ring, or a filled tab in a tab list} -body {
    # The Data page has no control of its own. drawing.test.tcl has the controls.
    $paths::pages select 3
    focus $paths::tabs
    update
    set seen [list [focus]]
    set rings {}
    for {set i 0} {$i < 12} {incr i} {
        ztk::inject . key Tab
        update
        set f [focus]
        if {$f in $seen} break
        lappend seen $f
    }
    foreach w $seen {
        focus $w
        update
        if {[winfo class $w] eq "TNotebook"} {
            if {"keys" ni [ztk::class $w]} {lappend rings $w}
        } elseif {[lindex [dict get [ztk::debug style $w] outline] 0] < 2} {lappend rings $w}
    }
    list $seen $rings
} -cleanup {
    $paths::pages select 0
    update
} -result [list [list $paths::tabs $paths::search [paths::palette day] $paths::theme $paths::help \
    [paths::tile symbols ACHARE02] $paths::split $paths::copylink $paths::pages $paths::statuscall] {}]

test shell-4.1b {a click on a tab shows no mark of the focus} -body {
    focus $paths::tabs
    ztk::inject . key Tab
    update
    set out [expr {"keys" in [ztk::class $paths::tabs]}]
    event generate $paths::tabs <ButtonPress-1> -x 2 -y 2
    event generate $paths::tabs <ButtonRelease-1> -x 2 -y 2
    focus $paths::tabs
    update
    lappend out [expr {"keys" in [ztk::class $paths::tabs]}]
} -cleanup {
    symbology::shell::tab symbols
    update
} -result {1 0}

test shell-4.2 {Shift+Tab goes back} -body {
    focus $paths::help
    update
    ztk::inject . key Tab -state 1
    update
    focus
} -result $paths::theme

test shell-4.3 {the arrow keys move between the six tabs} -body {
    set out {}
    focus $paths::tabs
    update
    foreach k {Right Right Right Right Right Left} {
        ztk::inject . key $k
        update
        lappend out [symbology::state::get tab]
    }
    set out
} -cleanup {
    symbology::shell::tab symbols
    update
} -result {lines patterns colours lab inspector lab}

test shell-4.4 {the arrow keys move the palette, and the focus follows} -body {
    set out {}
    focus [paths::palette day]
    update
    foreach k {Right Right Right Left} {
        ztk::inject . key $k
        update
        lappend out [symbology::state::get palette] [winfo name [focus]]
    }
    set out
} -cleanup {
    symbology::state::set palette day
} -result {dusk dusk night night day day night night}

test shell-4.5 {braces move the mode tab, and F2 moves the palette} -body {
    set out {}
    shell::key $paths::split braceright 1
    lappend out [symbology::state::get tab]
    shell::key $paths::split braceleft 1
    shell::key $paths::split braceleft 1
    lappend out [symbology::state::get tab]
    shell::key $paths::split F2
    lappend out [symbology::state::get palette]
    shell::key $paths::split F2 1
    lappend out [symbology::state::get palette]
} -cleanup {
    symbology::shell::tab symbols
    symbology::state::set palette day
    update
} -result {lines inspector dusk day}

test shell-4.6 {slash puts the focus in the search, and the search keeps a typed brace} -body {
    shell::key $paths::split slash
    set f [focus]
    ztk::inject . text "a\}"
    update
    set text [$paths::search get]
    ztk::inject . key Escape
    update
    list $f $text [$paths::search get] [symbology::state::get tab]
} -cleanup {
    $paths::search delete 0 end
} -result [list $paths::search "a\}" "" symbols]

test shell-4.7 {no global key is a bare letter or a digit} -body {
    set bad {}
    foreach row [ztk::shortcut list] {
        lassign $row action keys
        foreach k $keys {
            if {[regexp {^[A-Za-z0-9]$} $k]} {lappend bad "$action $k"}
        }
    }
    list [llength [ztk::shortcut list]] $bad
} -match glob -result {* {}}

test shell-4.8 {Primary+] and Primary+[ move the pages of the detail} -constraints notMac98 -body {
    set out {}
    shell::key $paths::split bracketright 4
    lappend out [winfo name [$paths::pages select]]
    shell::key $paths::split bracketleft 4
    shell::key $paths::split bracketleft 4
    lappend out [winfo name [$paths::pages select]]
} -cleanup {
    $paths::pages select 0
} -result {grounds data}

# ---- the tabs, the state, and the route ----------------------------------------

test shell-5.1 {a tab change sets the state, the route, and the window title} -body {
    focus $paths::tabs
    update
    ztk::inject . key Right
    ztk::inject . key Right
    update
    list [symbology::state::get tab] [app::route] [symbology::state::get route] [wm title .]
} -cleanup {
    symbology::shell::tab symbols
    update
} -result {patterns #patterns/AIRARE02 #patterns/AIRARE02 {tile57 symbology: #patterns/AIRARE02}}

test shell-5.2 {each tab gives its route head and its first item, or its line in the browse pane} -body {
    set out {}
    foreach tab $symbology::route::heads {
        symbology::shell::tab $tab
        update
        lappend out [regsub {^(#lab|#inspector)/.*} [app::route] {\1}] [expr {[$paths::browsenote cget -text] ne ""}]
    }
    set out
} -cleanup {
    symbology::shell::tab symbols
    update
} -result [list #symbols/ACHARE02 1 #lines/ACHARE51 1 #patterns/AIRARE02 1 #colours/ADINF 1 #lab 1 #inspector 1]

test shell-5.3 {a palette change goes to the route} -body {
    [paths::palette night] invoke
    list [symbology::state::get palette] [app::route]
} -cleanup {
    symbology::state::set palette day
} -result {night #symbols/ACHARE02?palette=night}

test shell-5.4 {--route "#patterns" starts on Patterns} -body {
    lassign [app::test::run $fixtures/shell-start.tcl --route #patterns] code out
    regexp {start=(.*)} $out -> start
    list $code [dict get $start tab] [dict get $start selected] [dict get $start route] \
        [dict get $start errors]
} -result {0 patterns patterns #patterns/AIRARE02 0}

test shell-5.5 {a bad route opens Symbols and says what was wrong} -body {
    lassign [app::test::run $fixtures/shell-start.tcl --route #nosuch/X] code out
    regexp {start=(.*)} $out -> start
    list $code [dict get $start tab] [dict get $start errors] \
        [string match "No tab nosuch. Ready. *" [dict get $start status]]
} -result {0 symbols 0 1}

# ---- light and dark -----------------------------------------------------------

test shell-6.1 {--dark gives the dark chrome} -body {
    lassign [app::test::run $fixtures/shell-start.tcl --dark] code out
    regexp {start=(.*)} $out -> start
    list $code [dict get $start scheme] [shell::rgb [dict get $start background]]
} -result [list 0 dark [dict get [symbology::theme colors dark] --bg]]

test shell-6.2 {the theme choice changes the chrome and the state, and is saved} -body {
    set out {}
    foreach choice {dark light} {
        symbology::shell::scheme $choice
        update
        lappend out [symbology::state::get scheme] [shell::rgb [dict get [ztk::debug style $paths::body] background]] \
            [app::prefs get theme.choice]
    }
    set out
} -cleanup {
    symbology::shell::scheme system
    update
} -result [list dark [dict get [symbology::theme colors dark] --bg] dark \
    light [dict get [symbology::theme colors light] --bg] light]

test shell-6.3 {the palette never changes the chrome} -body {
    set before [ztk::debug style $paths::body]
    [paths::palette night] invoke
    update
    expr {[ztk::debug style $paths::body] eq $before}
} -cleanup {
    symbology::state::set palette day
} -result 1

test shell-6.4 {each chrome text keeps 4.5:1 on its fill, in light and dark} -body {
    set bad {}
    set texts [list $paths::name $paths::search [paths::tile symbols ACHARE03] $paths::detailid \
        $paths::detaildesc $paths::statustext $paths::statuscall [paths::page drawing].empty.note]
    foreach scheme {light dark} {
        symbology::shell::scheme $scheme
        update
        foreach w $texts {
            lassign [shell::pair $w] fg bg
            set c [symbology::theme contrast $fg $bg]
            if {$c < 4.5} {lappend bad [format "%s %s %s on %s: %.2f" $scheme $w $fg $bg $c]}
        }
        set colours [symbology::theme colors $scheme]
        foreach {fg bg} {--fg --bg --muted --bg --accent-fg --accent --fg --field-bg --fg --surface --muted --surface} {
            set c [symbology::theme contrast [dict get $colours $fg] [dict get $colours $bg]]
            if {$c < 4.5} {lappend bad [format "%s %s on %s: %.2f" $scheme $fg $bg $c]}
        }
    }
    set bad
} -cleanup {
    symbology::shell::scheme system
    update
} -result {}

test shell-6.5 {the contrast check fails a weak pair, and finds the fill of a far parent} -body {
    # The labels have no fill, and the middle frame has no fill, so the
    # fill comes from the outer frame.
    frame .ctl -background #ffffff -borderwidth 0
    frame .ctl.mid -background "" -borderwidth 0
    ttk::label .ctl.mid.weak -text weak -foreground #777777
    ttk::label .ctl.mid.strong -text strong -foreground #2a2721
    pack .ctl.mid.weak .ctl.mid.strong -side top
    pack .ctl.mid
    place .ctl -x 0 -y 0 -width 200 -height 100
    update
    lmap w {.ctl.mid.weak .ctl.mid.strong} {
        lassign [shell::pair $w] fg bg
        list $fg $bg [expr {[symbology::theme contrast $fg $bg] >= 4.5}]
    }
} -cleanup {
    destroy .ctl
    update
} -result [list [list #777777 #ffffff 0] [list #2a2721 #ffffff 1]]

# ---- the status bar -----------------------------------------------------------

test shell-7.1 {the status bar has the counts and the last engine call} -body {
    list [$paths::statustext cget -text] \
        [regexp {^last call: .+, [0-9.]+ ms$} [$paths::statuscall cget -text]] \
        [dict get [ztk::accessible $paths::statustext] -role]
} -result {{Ready. 725 symbols, 65 line styles, 25 patterns, 67 colours.} 1 status}

test shell-7.2 {a timed engine call shows in the status bar} -body {
    symbology::timed engine::list pattern
    string match "last call: list pattern, * ms" [$paths::statuscall cget -text]
} -result 1

# ---- narrow -------------------------------------------------------------------

test shell-8.1 {at 390x844 the browse pane has the full width, and the splitter and the detail hide} -body {
    shell::size 390 844
    list [winfo width $paths::browse] [winfo width $paths::body] \
        [winfo ismapped $paths::split] [winfo ismapped $paths::detail] \
        [winfo ismapped $paths::tabs] [winfo ismapped $paths::modes]
} -cleanup {
    shell::size 1280 800
} -result {390 390 0 0 0 1}

test shell-8.2 {at 390x844 no widget overlaps another} -body {
    shell::size 390 844
    shell::overlaps .
} -cleanup {
    shell::size 1280 800
} -result {}

test shell-8.3 {at 1280x800 and 1024x768 no widget overlaps another} -body {
    set out [shell::overlaps .]
    shell::size 1024 768
    lappend out {*}[shell::overlaps .]
} -cleanup {
    shell::size 1280 800
} -result {}

test shell-8.4 {the list box of the modes changes the tab} -body {
    shell::size 390 844
    $paths::modes current 2
    event generate $paths::modes <<ComboboxSelected>>
    update
    list [symbology::state::get tab] [app::route]
} -cleanup {
    symbology::shell::tab symbols
    shell::size 1280 800
} -result {patterns #patterns/AIRARE02}

test shell-8.5 {the overlap check finds two frames that overlap and a frame past its parent} -body {
    # The frames are one level down, so the check must also go into the
    # children of a child.
    frame .ctl -borderwidth 0
    frame .ctl.box -borderwidth 0
    foreach {name x y} {a 0 0 b 25 25 c 180 0} {
        frame .ctl.box.$name -borderwidth 0
        place .ctl.box.$name -x $x -y $y -width 50 -height 50
    }
    place .ctl.box -x 0 -y 0 -relwidth 1 -relheight 1
    place .ctl -x 0 -y 0 -width 200 -height 100
    update
    shell::overlaps .ctl
} -cleanup {
    destroy .ctl
    update
} -result {{.ctl.box.a overlaps .ctl.box.b} {.ctl.box.c is outside .ctl.box}}

# ---- the boundaries of the app ------------------------------------------------

test shell-9.1 {only engine.tcl calls tile57::} -body {
    set bad {}
    foreach ns [list ::symbology {*}[namespace children ::symbology] ::app] {
        foreach p [info procs ${ns}::*] {
            if {[string match *tile57::* [info body $p]]} {lappend bad $p}
        }
    }
    set bad
} -result {}

test shell-9.1b {the pictures have the density of the screen, also after a move to another one} -body {
    lassign [app::test::run $fixtures/density.tcl --scale 2] code out
    # The file has no test of its own, so the exit code says nothing.
    lrange [split [string trim $out] \n] 0 1
} -result {{start 2 72 2 2} {moved 1 72 1 1}}

test shell-9.2 {the sheets of the app have no diagnostics} -body {
    lmap id $symbology::shell::sheets {ztk::style diagnostics $id}
} -result {{} {} {}}

test shell-9.3 {no background error} -body {
    update
    set symbology::errors
} -result {}
