# The checks of the keyboard: the regions, the order of Escape, the global
# keys beside the type-ahead and the text fields, the help sheet, and the
# box "go to anything". The widget paths come from paths.tcl.

namespace eval keys {}

# One key to the focus widget of the window W.
proc keys::key {keysym {state 0} {w .}} {
    ztk::inject $w key $keysym -state $state
    update
}

proc keys::settle {} {
    after 900 {set ::keys::done 1}
    vwait ::keys::done
    update
}

proc keys::start {} {
    foreach w [list $paths::helpsheet $paths::goto] {symbology::keys::Shut $w}
    $paths::search delete 0 end
    if {[symbology::splitter::wide $paths::split]} symbology::shell::Wide
    foreach tab {symbols lines patterns colours} {dict set symbology::shell::drawer $tab 0}
    symbology::history::open #symbols/ACHARE02
    symbology::shell::ShowDrawer
    focus -force .
    symbology::browse::focus
    settle
}

wm geometry . 1280x800
update
keys::start

# ---- the regions ------------------------------------------------------------------

test keys-1.1 {F6 goes through the regions on the screen, and Shift+F6 goes back} -body {
    set out {}
    foreach s {0 0 0 0 1 1} {
        keys::key F6 $s
        lappend out [symbology::keys::Of [focus]]
    }
    set out
} -cleanup keys::start -result {detail status header browse header status}

test keys-1.2 {F6 goes to the debug drawer when it is open and has a tab stop} -body {
    ttk::button $paths::drawer.probe -text Probe
    pack $paths::drawer.probe
    set out {}
    keys::key F8
    foreach s {0 0 0} {
        keys::key F6
        lappend out [symbology::keys::Of [focus]]
    }
    set out
} -cleanup {
    destroy $paths::drawer.probe
    keys::start
} -result {detail drawer status}

test keys-1.3 {a region keeps its last focus} -body {
    focus $paths::search
    update
    keys::key F6
    set a [focus]
    keys::key F6 1
    list [expr {$a eq [paths::tile symbols ACHARE02]}] [focus]
} -cleanup keys::start -result [list 1 $paths::search]

test keys-1.4 {the focus never stays in a hidden widget} -body {
    set out {}
    # A tab change from the list goes to the new list.
    keys::key braceright 1
    lappend out [string match [paths::list lines].* [focus]]
    # The pages of the detail go away in the Colours tab.
    focus $paths::pages
    symbology::shell::tab colours
    update
    lappend out [symbology::keys::Of [focus]] [winfo viewable [focus]]
    # The Lab has no list yet.
    symbology::browse::focus
    symbology::shell::tab lab
    update
    lappend out [winfo viewable [focus]]
    symbology::shell::tab symbols
    symbology::browse::focus
    keys::key backslash
    lappend out [winfo ismapped $paths::browse] [symbology::keys::Of [focus]]
} -cleanup keys::start -result {1 detail 1 1 0 detail}

# ---- Escape ------------------------------------------------------------------------

test keys-2.1 {Escape in the wide detail gives the list back, then goes to the list} -body {
    set out {}
    keys::key backslash
    keys::key Escape
    lappend out [winfo ismapped $paths::browse] [symbology::keys::Of [focus]]
    keys::key Escape
    lappend out [focus] [symbology::state::get item]
} -cleanup keys::start -result [list 1 detail [paths::tile symbols ACHARE02] ACHARE02]

test keys-2.2 {Escape in a field of the detail goes to the list} -body {
    set out {}
    foreach class {ttk::entry ttk::spinbox ttk::combobox} {
        set w [paths::page drawing].probe
        $class $w
        pack $w
        update
        focus $w
        update
        keys::key Escape
        lappend out [focus]
        destroy $w
    }
    lsort -unique $out
} -cleanup keys::start -result [paths::tile symbols ACHARE02]

test keys-2.3 {Escape closes the list of a combobox, and the focus stays in it} -body {
    set w [paths::page drawing].probe
    ttk::combobox $w -values {a b c} -state readonly
    pack $w
    update
    focus $w
    update
    keys::key Down
    keys::key Escape
    set first [focus]
    keys::key Escape
    list [expr {$first eq $w}] [focus]
} -cleanup {
    destroy $w
    keys::start
} -result [list 1 [paths::tile symbols ACHARE02]]

test keys-2.4 {a command of onescape runs before the other steps} -body {
    set keys::sheet 1
    symbology::keys::onescape {apply {{} {
        set was $::keys::sheet
        set ::keys::sheet 0
        return $was
    }}}
    focus $paths::pages
    update
    keys::key Escape
    set a [focus]
    keys::key Escape
    list $a [focus]
} -cleanup {
    set symbology::keys::escapes {}
    keys::start
} -result [list $paths::pages [paths::tile symbols ACHARE02]]

# ---- the global keys -----------------------------------------------------------------

test keys-3.1 {a letter or a digit in a list changes only the item} -body {
    set bad {}
    set items {}
    foreach c [split abcdefghijklmnopqrstuvwxyz0123456789 {}] {
        set before [dict remove [symbology::state] item route status]
        symbology::browse::focus
        # The pause of the type-ahead is in system time, and the clock of
        # the test is virtual, so each key starts a new text here.
        set symbology::grid::S([paths::list symbols],typedAt) 0
        keys::key $c
        keys::settle
        dict set items [string index [symbology::state::get item] 0] 1
        if {[dict remove [symbology::state] item route status] ne $before
                || ![string match [paths::list symbols].* [focus]]} {lappend bad $c}
    }
    # The items start with many letters, so the keys did the type-ahead.
    list $bad [expr {[dict size $items] > 15}]
} -cleanup keys::start -result {{} 1}

test keys-3.2 {the punctuation keys do not type in a list, and they work there} -body {
    keys::key slash
    set out [focus]
    symbology::browse::focus
    keys::key question 1
    lappend out [winfo exists $paths::helpsheet]
} -cleanup keys::start -result [list $paths::search 1]

test keys-3.3 {F4 and Shift+F4 go through the usual ground and the six grounds} -body {
    set out {}
    foreach s {0 0 1 1 1} {
        keys::key F4 $s
        lappend out [symbology::state::get ground]
    }
    set out
} -cleanup keys::start -result {LANDA DEPIT LANDA usual DEPDW}

test keys-3.4 {each key of the table has a label, and one key has one action} -body {
    set bad {}
    set seen {}
    foreach row [ztk::shortcut list] {
        lassign $row action keys label
        if {$label eq "" || $label eq $action} {lappend bad "$action has no label"}
        foreach k $keys {
            if {[dict exists $seen $k]} {lappend bad "$k has two actions"}
            dict set seen $k 1
        }
    }
    set bad
} -result {}

# ---- the help --------------------------------------------------------------------------

test keys-4.1 {the help lists each global key, and Escape gives the focus back} -body {
    set before [focus]
    keys::key question 1
    set t $paths::helpsheet.keys
    set shown [lmap row [$t children g0] {$t item $row -text}]
    set missing {}
    foreach row [ztk::shortcut list] {
        set key [ztk::shortcut accelerator [lindex $row 0]]
        if {$key ni $shown} {lappend missing $key}
    }
    set groups [lmap g [$t children {}] {$t item $g -text}]
    set in [focus]
    keys::key Escape 0 $paths::helpsheet
    list $missing [lrange $groups 0 2] [expr {$in eq $t}] [winfo exists $paths::helpsheet] \
        [expr {[focus] eq $before}]
} -cleanup keys::start -result {{} {Global Lists Search} 1 0 1}

test keys-4.2 {the help button opens the help, and ? closes it} -body {
    $paths::help invoke
    update
    set out [winfo exists $paths::helpsheet]
    keys::key question 1 $paths::helpsheet
    lappend out [winfo exists $paths::helpsheet]
} -cleanup keys::start -result {1 0}

test keys-4.3 {a part of the app adds a group and a key to the help} -body {
    set groups $symbology::keys::groups
    ztk::shortcut add probe F12 -label "Probe" -command {}
    symbology::keys::group "Probe keys" {{X {A probe}}}
    set all [symbology::keys::Groups]
    list [expr {{F12 Probe} in [dict get $all Global]}] [dict get $all "Probe keys"]
} -cleanup {
    ztk::shortcut remove probe
    set symbology::keys::groups $groups
} -result {1 {{X {A probe}}}}

# ---- go to anything ----------------------------------------------------------------------

test keys-5.1 {Primary+K, an ID, and Enter: the item in its tab, with the focus in its list} -body {
    keys::key k 4
    ztk::inject $paths::goto text depvs
    update
    set rows [lmap r [$paths::goto.list children {}] {$paths::goto.list item $r -text}]
    keys::key Return 0 $paths::goto
    keys::settle
    list [lindex $rows 0] [symbology::state::get route] [winfo exists $paths::goto] \
        [expr {[focus] eq [paths::list colours]}]
} -cleanup keys::start -result [list "DEPVS  Very shallow water" #colours/DEPVS 0 1]

test keys-5.2 {Down chooses the second result, at most 10 results show} -body {
    keys::key k 4
    ztk::inject $paths::goto text boy
    update
    set rows [$paths::goto.list children {}]
    keys::key Down 0 $paths::goto
    set second [lindex [split [$paths::goto.list item [lindex $rows 1] -text] " "] 0]
    keys::key Return 0 $paths::goto
    keys::settle
    list [llength $rows] [expr {[symbology::state::get item] eq $second}]
} -cleanup keys::start -result {10 1}

test keys-5.3 {a link in the box opens, and Escape closes the box with no change} -body {
    keys::key k 4
    ztk::inject $paths::goto text "#lines/navare51?palette=dusk"
    update
    keys::key Return 0 $paths::goto
    keys::settle
    set route [symbology::state::get route]
    keys::key k 4
    ztk::inject $paths::goto text boy
    update
    keys::key Escape 0 $paths::goto
    list $route [expr {[symbology::state::get route] eq $route}] [winfo exists $paths::goto] \
        [string match [paths::list lines].* [focus]]
} -cleanup keys::start -result {{#lines/NAVARE51?palette=dusk} 1 0 1}

test keys-5.4 {a part of the app adds places} -body {
    symbology::keys::places {apply {{} {return {{LIGHTS class #lab/LIGHTS {Light}}}}}}
    keys::key k 4
    ztk::inject $paths::goto text lights
    update
    set row [lindex [$paths::goto.list children {}] 0]
    set text [$paths::goto.list item $row -text]
    keys::key Return 0 $paths::goto
    keys::settle
    list $text [symbology::state::get route] [winfo viewable [focus]]
} -cleanup {
    set symbology::keys::sources {}
    keys::start
} -result {{LIGHTS  Light} #lab/LIGHTS 1}

test keys-9.1 {no background error} -body {
    harness::restore
    set symbology::errors
} -result {}
