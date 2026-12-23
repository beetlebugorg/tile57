# The links of the symbology app: a route opens its view, and the views
# that the user saw are a list with back and forward.
#
#   symbology::history::open TEXT   ;# opens a link, such as "#symbols/BOYCAN11"
#   symbology::history::apply DICT  ;# sets the state from a dict of route parse
#   symbology::history::back        ;# the view before; 0 when there is none
#   symbology::history::forward
#   symbology::history::entries     ;# {INDEX {ROUTE ...}}
#   symbology::history::notice TEXT ?IDS? ;# the message bar; "" closes it
#
# The entries follow the state key "route" (shell.tcl). A new tab or a new
# item is a new entry. A change of the palette, the ground, the page, or
# the case changes the current entry. The entry comes at idle time, so one
# action that changes the tab and the item gives one entry.
#
# A link with a bad part opens the good parts, and the message bar under
# the header says what was wrong. For an unknown ID, the first item of the
# tab gets the selection, and the bar has a button for each close ID. The
# bar closes with its button, or when the user goes to another item.

namespace eval symbology::history {
    variable entries {}
    variable index -1
    variable timer {}
    variable limit 100
    # The entry that the message bar belongs to.
    variable noticed {}
    # Tab -> the noun of an item in the notes of route.tcl.
    variable nouns {symbols symbol lines {line style} patterns pattern colours colour}
}

proc symbology::history::entries {} {
    variable entries
    variable index
    Record
    return [list $index $entries]
}

# The part of a route that makes a new entry: the tab and the item.
proc symbology::history::Head {route} {
    # A pan of the Inspector is not another view.
    return [regsub {^(#inspector/[^@]*)@.*} [lindex [split $route ?] 0] {\1}]
}

proc symbology::history::Changed {key route} {
    variable timer
    if {$timer eq ""} {set timer [after idle symbology::history::Record]}
}

proc symbology::history::Record {} {
    variable entries
    variable index
    variable timer
    variable limit
    variable noticed
    after cancel $timer
    set timer {}
    set route [symbology::state::get route]
    if {$route eq ""} return
    if {$index >= 0 && [Head [lindex $entries $index]] eq [Head $route]} {
        lset entries $index $route
        return
    }
    set entries [lrange $entries 0 $index]
    lappend entries $route
    if {[llength $entries] > $limit} {set entries [lrange $entries end-[expr {$limit - 1}] end]}
    set index [expr {[llength $entries] - 1}]
    if {$noticed ne [Head $route]} {notice ""}
}

proc symbology::history::back {} {return [Step -1]}
proc symbology::history::forward {} {return [Step 1]}

proc symbology::history::Step {dir} {
    variable entries
    variable index
    Record
    set to [expr {$index + $dir}]
    if {$to < 0 || $to >= [llength $entries]} {
        symbology::state::set status [expr {$dir < 0 ? "No earlier view." : "No later view."}]
        return 0
    }
    set index $to
    notice ""
    apply [symbology::route parse [lindex $entries $to] [symbology::browse::ids]]
    Record
    symbology::state::set status "[expr {$dir < 0 ? {Back} : {Forward}}] to [Head [lindex $entries $index]]."
    return 1
}

proc symbology::history::open {text} {
    set r [symbology::route parse $text [symbology::browse::ids]]
    apply $r
    if {[dict get $r note] eq ""} {
        symbology::state::set status "Opened [symbology::state::get route]."
    } else {
        symbology::state::set status "[dict get $r note]."
    }
    return [symbology::state::get route]
}

# Sets the state from a dict of `symbology::route parse`: a key with no
# value sets the default of the key.
proc symbology::history::apply {r} {
    variable noticed
    variable nouns
    set tab [dict get $r tab]
    foreach {key default} {palette day ground usual page drawing} {
        set v [dict get $r $key]
        symbology::state::set $key [expr {$v eq "" ? $default : $v}]
    }
    set case [symbology::state::get case]
    set n [dict get $r case]
    dict set case index [expr {$n eq "" ? 0 : $n - 1}]
    symbology::state::set tab $tab
    set item [dict get $r item]
    set note [dict get $r note]
    set close {}
    if {$item eq "" && [dict exists $nouns $tab]
            && [regexp "(?:^|\\. )No [dict get $nouns $tab] (\\S+)" $note -> bad]} {
        set d [symbology::browse::ids]
        set ids [dict get $d [dict get {symbols symbol lines linestyle patterns pattern colours colour} $tab]]
        set close [symbology::search near $bad $ids]
        set item [lindex $ids 0]
    }
    if {$item ne ""} {symbology::state::set item $item}
    if {$tab eq "inspector"} {
        symbology::state::set place [expr {[dict get $r lon] eq "" ? {} : [list [dict get $r lon] [dict get $r lat] [dict get $r zoom]]}]
    }
    # The other tabs keep the preset of the Lab.
    if {$tab eq "lab"} {symbology::state::set preset [dict get $r preset]}
    # The case is last: a new item sets its own first case.
    symbology::state::set case $case
    if {$note ne ""} {
        set noticed [Head [symbology::route of [symbology::state]]]
        notice $note. $close
    }
}

# ---- the message bar ---------------------------------------------------------

proc symbology::history::create {} {
    set f .notice
    frame $f -borderwidth 0
    ztk::class $f add notice
    ttk::label $f.text -text "" -anchor w -justify left
    ztk::accessible $f.text -role alert
    # The text and the Close button, then a row of the close IDs.
    frame $f.row -borderwidth 0
    for {set i 0} {$i < 3} {incr i} {
        ttk::button $f.id$i -text ""
        ztk::class $f.id$i add link
    }
    ttk::button $f.close -text "Close" -command {symbology::history::notice ""}
    grid $f.text -row 0 -column 0 -sticky ew -padx 12 -pady 6
    grid $f.close -row 0 -column 1 -sticky ne -padx 12 -pady 6
    grid columnconfigure $f 0 -weight 1
    bind $f <Configure> [list symbology::history::Wrap $f %w]
    symbology::state::on route symbology::history::Changed
}

proc symbology::history::Wrap {f width} {
    $f.text configure -wraplength [expr {max(120, $width - [winfo reqwidth $f.close] - 48)}]
}

proc symbology::history::notice {text {ids {}}} {
    variable noticed
    set f .notice
    if {$text eq ""} {
        set noticed {}
        if {[winfo manager $f] eq ""} return
        set had [string match $f.* [focus]]
        pack forget $f
        if {$had} symbology::keys::land
        return
    }
    if {[llength $ids]} {append text " Close IDs:"}
    $f.text configure -text $text
    for {set i 0} {$i < 3} {incr i} {
        set id [lindex $ids $i]
        pack forget $f.id$i
        $f.id$i configure -text $id -command [list symbology::history::Close $id]
        if {$id ne ""} {pack $f.id$i -in $f.row -side left}
    }
    if {[llength $ids]} {
        grid $f.row -row 1 -column 0 -columnspan 2 -sticky w -padx 6 -pady {0 6}
    } else {
        grid forget $f.row
    }
    pack $f -side top -fill x -after .rule1
}

# A close ID of the message bar: it opens in the current tab.
proc symbology::history::Close {id} {
    symbology::state::set item $id
    notice ""
    symbology::keys::land
}
