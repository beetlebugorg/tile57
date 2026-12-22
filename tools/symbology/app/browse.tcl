# The browse side of the symbology app: the lists of the four catalogue
# tabs, the search, and the join of the selection and the state.
#
#   symbology::browse::create         ;# makes the parts; the shell calls it once
#   symbology::browse::widget TAB     ;# the list widget of a tab, or ""
#   symbology::browse::ids            ;# kind -> the IDs, for symbology::route parse
#   symbology::browse::item TAB ID    ;# the dict of one item, or ""
#   symbology::browse::focus          ;# the focus goes to the selected item;
#                                      # a wide detail ends first
#   symbology::browse::copy TEXT WHAT ;# puts TEXT on the clipboard, and says so
#
# The symbols and the patterns are grids, the line styles are rows
# (grid.tcl), and the colours are a table (colours.tcl). A list is made at
# the first show of its tab. The four lists have the same commands.
#
# The selection of a list sets the state key "item", and a change of the
# state selects the item in the list. A tab with no selected item selects
# its first item.
#
# The search filters the list of the current tab 80 ms after the last key.
# The best match is the first item. A line over the list has the count, and
# a button for each other tab with a match. With no match, the detail shows
# "No item matches". The selected item stays in the state, and it comes back
# at the end of the search. A wide detail hides the list and the line of the
# counts, so the first text of a search ends the wide detail.

namespace eval symbology::browse {
    # Tab -> the kind of engine::list, the widget, the namespace of its
    # commands, and the nouns of one item and of more.
    variable lists {
        symbols {symbol .body.browse.grid symbology::grid symbol symbols}
        lines {linestyle .body.browse.lines symbology::grid {line style} {line styles}}
        patterns {pattern .body.browse.patterns symbology::grid pattern patterns}
        colours {color .body.browse.colours symbology::colours colour colours}
    }
    # Tab -> ID -> the dict of the item.
    variable items {}
    # The text of the search, and its timer.
    variable query {}
    variable timer {}
    variable delay 80
    # Tab -> the IDs that match the search.
    variable found {}
}

proc symbology::browse::create {} {
    variable lists
    variable items
    dict for {tab spec} $lists {
        set d {}
        foreach item [engine::list [lindex $spec 0]] {dict set d [dict get $item id] $item}
        dict set items $tab $d
    }

    frame .body.browse.found -borderwidth 0
    ztk::class .body.browse.found add found
    ttk::label .body.browse.found.text -text "" -justify left -anchor w
    bind .body.browse.found <Configure> {.body.browse.found.text configure -wraplength [expr {%w - 24}]}
    # The buttons are in a packed row: the height of a flex container that
    # wraps does not follow each change of its text.
    frame .body.browse.found.row -borderwidth 0
    pack .body.browse.found.text -side top -fill x -padx 12 -pady {8 2}
    pack .body.browse.found.row -side top -fill x -padx 8 -pady {0 6}
    foreach tab [dict keys $lists] {
        ttk::button .body.browse.found.$tab -text "" -takefocus 1 \
            -command [list symbology::browse::GoTab $tab]
        ztk::class .body.browse.found.$tab add link
    }

    symbology::token::create .body.detail.token
    symbology::shell::mount whole .body.detail.token colours

    ttk::button .body.detail.head.copy -text "Copy link" -command symbology::browse::CopyLink
    ztk::class .body.detail.head.copy add copylink
    pack .body.detail.head.copy -side right -anchor n -before .body.detail.head.id

    .hdr.search configure -textvariable symbology::browse::query
    trace add variable symbology::browse::query write {apply {args {symbology::browse::Typed}}}
    bind .hdr.search <Key-Down> {symbology::browse::First; break}
    bind .hdr.search <Key-Return> {symbology::browse::First; break}

    symbology::state::on tab symbology::browse::TabChanged
    symbology::state::on item symbology::browse::ItemChanged
    symbology::state::on palette symbology::browse::PaletteChanged
}

proc symbology::browse::widget {tab} {
    variable lists
    if {![dict exists $lists $tab]} {return ""}
    return [lindex [dict get $lists $tab] 1]
}

proc symbology::browse::ids {} {
    variable items
    set out {}
    dict for {tab kind} {symbols symbol lines linestyle patterns pattern colours colour} {
        dict set out $kind [dict keys [dict get $items $tab]]
    }
    return $out
}

proc symbology::browse::item {tab id} {
    variable items
    if {![dict exists $items $tab $id]} {return ""}
    return [dict get $items $tab $id]
}

# Runs a command of the list of a tab, such as "Run lines select ID".
proc symbology::browse::Run {tab op args} {
    variable lists
    lassign [dict get $lists $tab] kind w ns
    return [${ns}::$op $w {*}$args]
}

# The list of a tab, made at the first call.
proc symbology::browse::Ensure {tab} {
    variable lists
    lassign [dict get $lists $tab] kind w ns
    if {[winfo exists $w]} return
    set opts [list -palette [symbology::state::get palette] \
        -command [list symbology::browse::Listen $tab]]
    if {$ns eq "symbology::grid"} {lappend opts -kind $kind -ratio [symbology::params screen]}
    ${ns}::create $w {*}$opts
    ${ns}::items $w [engine::list $kind]
    symbology::shell::mount browse $w $tab
}

# The lists draw their pictures at the density of the screen.
proc symbology::browse::screen {} {
    variable lists
    dict for {tab spec} $lists {
        lassign $spec kind w ns
        if {$ns eq "symbology::grid" && [winfo exists $w]} {${ns}::ratio $w [symbology::params screen]}
    }
}

# The calls of a list: "select ID", "open ID", and "copy ID".
proc symbology::browse::Listen {tab op id} {
    if {$op eq "copy"} {
        copy $id $id
        return
    }
    if {$tab ne [symbology::state::get tab]} return
    symbology::state::set item $id
    if {$op eq "open"} {symbology::keys::region detail}
}

proc symbology::browse::copy {text what} {
    clipboard clear
    clipboard append $text
    symbology::state::set status "Copied $what."
}

# In a browser, the link has the address of the page, so it opens anywhere.
proc symbology::browse::CopyLink {} {
    set text [symbology::state::get route]
    if {[info exists ::symbology::web::address]} {
        set text $::symbology::web::address#[string trimleft $text #]
    }
    copy $text "the link $text"
}

proc symbology::browse::focus {} {
    set tab [symbology::state::get tab]
    if {[widget $tab] eq ""} {return 0}
    Uncover
    return [Run $tab focus]
}

# The end of the wide detail, which hides the list. The layout runs now: a
# hidden list has no size, so it cannot scroll to an item.
proc symbology::browse::Uncover {} {
    if {![symbology::splitter::wide .body.split]} return
    symbology::shell::Wide
    update idletasks
}

# ---- the state ----------------------------------------------------------------

proc symbology::browse::TabChanged {key tab} {
    variable lists
    variable found
    if {![dict exists $lists $tab]} {
        set found {}
        Found
        after idle symbology::keys::settle
        return
    }
    Ensure $tab
    if {[symbology::state::get item] eq ""} {
        symbology::state::set item [Run $tab selection]
    }
    Filter
    # A route can set the item before the tab has its list.
    ItemChanged item [symbology::state::get item]
    Show
    # The focus leaves a list that hides.
    after idle symbology::keys::settle
}

proc symbology::browse::ItemChanged {key id} {
    variable query
    set tab [symbology::state::get tab]
    if {$id eq "" || [item $tab $id] eq "" || ![winfo exists [widget $tab]]} return
    if {[Run $tab selection] ne $id} {
        # An item that the search hides ends the search.
        if {[catch {Run $tab select $id}]} {
            set query {}
            Filter
            Run $tab select $id
        }
    }
    Found
    Show
}

proc symbology::browse::PaletteChanged {key palette} {
    variable lists
    dict for {tab spec} $lists {
        if {[winfo exists [lindex $spec 1]]} {Run $tab palette $palette}
    }
    symbology::token::palette .body.detail.token $palette
    # The hex of a colour is different in each palette.
    if {$symbology::browse::query ne ""} Filter
    ztk::announce "[string totitle $palette] palette"
}

# The head of the detail, and the token of the Colours tab.
proc symbology::browse::Show {} {
    set tab [symbology::state::get tab]
    set d [item $tab [symbology::state::get item]]
    if {$d eq ""} return
    if {[NoMatch]} {
        .body.detail.head.id configure -text "No item matches"
        .body.detail.head.desc configure -text [Matches $tab]
        return
    }
    .body.detail.head.id configure -text [dict get $d id]
    .body.detail.head.desc configure -text [symbology::text describe [dict get $d description]]
    if {$tab eq "colours"} {
        symbology::token::show .body.detail.token $d [item colours DEPDW]
        symbology::token::palette .body.detail.token [symbology::state::get palette]
    }
}

# The items as places of the box "go to anything": {ID KIND ROUTE TEXT}.
# TEXT is the search, and only the items that match it come back.
proc symbology::browse::Places {text} {
    variable items
    variable lists
    set out {}
    foreach tab [dict keys $lists] {
        set all [dict get $items $tab]
        foreach id [symbology::search match $tab $text [dict values $all]] {
            lappend out [list $id [lindex [dict get $lists $tab] 3] \
                [symbology::route of [dict create tab $tab item $id]] \
                [symbology::text describe [dict get $all $id description]]]
        }
    }
    return $out
}

# ---- the search ---------------------------------------------------------------

proc symbology::browse::Typed {} {
    variable timer
    variable delay
    after cancel $timer
    set timer [after $delay symbology::browse::Search]
}

proc symbology::browse::Search {} {
    variable query
    set tab [symbology::state::get tab]
    if {[widget $tab] eq ""} return
    if {[string trim $query] ne ""} Uncover
    Filter
    Show
    if {[string trim $query] ne ""} {
        symbology::state::set status "[Matches $tab] [Others $tab]"
    } else {
        symbology::state::set status "The list shows each item."
        set id [symbology::state::get item]
        if {$id ne ""} {Run $tab select $id}
    }
}

# The IDs of a tab that match the search, the best match first.
proc symbology::browse::Match {tab} {
    variable items
    variable query
    set palette [symbology::state::get palette]
    set list {}
    dict for {id d} [dict get $items $tab] {
        if {$tab eq "colours"} {dict set d hex [dict get $d $palette]}
        lappend list $d
    }
    return [symbology::search match $tab $query $list]
}

# Filters the list of the current tab, and sets the line of the counts.
proc symbology::browse::Filter {} {
    variable lists
    variable query
    variable found
    variable timer
    after cancel $timer
    set tab [symbology::state::get tab]
    if {[widget $tab] eq ""} return
    set found {}
    if {[string trim $query] eq ""} {
        Run $tab filter
    } else {
        foreach t [dict keys $lists] {dict set found $t [Match $t]}
        Run $tab filter [dict get $found $tab]
    }
    Found
}

# 1 when the search has no match in the current tab.
proc symbology::browse::NoMatch {} {
    variable found
    set tab [symbology::state::get tab]
    return [expr {[dict exists $found $tab] && ![llength [dict get $found $tab]]}]
}

# "12 symbols", "1 pattern".
proc symbology::browse::Count {tab n} {
    variable lists
    lassign [dict get $lists $tab] kind w ns one more
    return "$n [expr {$n == 1 ? $one : $more}]"
}

# "12 symbols match "boy"."
proc symbology::browse::Matches {tab} {
    variable lists
    variable found
    variable query
    set n [llength [dict get $found $tab]]
    set q [string trim $query]
    if {[string length $q] > 40} {set q "[string range $q 0 39]..."}
    if {!$n} {return "No [lindex [dict get $lists $tab] 3] matches \"$q\"."}
    return "[Count $tab $n] [expr {$n == 1 ? {matches} : {match}}] \"$q\"."
}

# "Also 3 line styles, 0 patterns, 1 colour."
proc symbology::browse::Others {tab} {
    variable lists
    variable found
    set out {}
    foreach t [dict keys $lists] {
        if {$t ne $tab} {lappend out [Count $t [llength [dict get $found $t]]]}
    }
    return "Also [join $out {, }]."
}

# The line over the list: the count of the matches, and a button for each
# other tab. A tab with no match has a disabled button.
proc symbology::browse::Found {} {
    variable lists
    variable found
    set f .body.browse.found
    set tab [symbology::state::get tab]
    if {![dict exists $found $tab]} {
        pack forget $f
        symbology::shell::cover ""
        return
    }
    set n [llength [dict get $found $tab]]
    set text [Matches $tab]
    set item [symbology::state::get item]
    if {$n && $item ne "" && $item ni [dict get $found $tab]} {
        append text " $item is not one of them."
    }
    $f.text configure -text $text
    foreach t [dict keys $lists] {
        set m [llength [dict get $found $t]]
        $f.$t configure -text [Count $t $m] -state [expr {$m ? "normal" : "disabled"}]
        pack forget $f.$t
        if {$t ne $tab} {pack $f.$t -in $f.row -side left}
    }
    if {[winfo manager $f] eq ""} {
        pack $f -in .body.browse -side top -fill x -before [lindex [pack slaves .body.browse] 0]
    }
    symbology::shell::cover [expr {$n ? "" : "Clear the search to see $item again."}]
}

# Down or Enter in the search: the first match gets the focus and the
# selection.
proc symbology::browse::First {} {
    variable found
    variable query
    set tab [symbology::state::get tab]
    if {[widget $tab] eq ""} return
    # The key can come before the timer of the search.
    Search
    if {[string trim $query] ne ""} {
        set id [lindex [dict get $found $tab] 0]
        if {$id eq ""} return
        Run $tab select $id
        symbology::state::set item $id
    }
    focus
}

# A count of an other tab: the tab opens with the same search.
proc symbology::browse::GoTab {tab} {
    symbology::state::set tab $tab
    focus
}
