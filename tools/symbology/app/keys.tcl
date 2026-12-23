# The keyboard of the symbology app: the regions, the order of Escape, the
# help sheet, and the box "go to anything".
#
#   symbology::keys::create            ;# the shell calls it once
#   symbology::keys::region NAME       ;# the focus goes to a region; 0 when it hides
#   symbology::keys::land              ;# the focus goes to the list, or to the
#                                       # detail when the list hides
#   symbology::keys::escape            ;# one level back
#   symbology::keys::onescape CMD      ;# CMD runs first at Escape; 1 ends the key
#   symbology::keys::group NAME ROWS   ;# a group of the help: {KEYS LABEL} rows
#   symbology::keys::settle            ;# moves the focus out of a hidden widget
#   symbology::keys::help              ;# opens or closes the help sheet
#   symbology::keys::goto              ;# opens the box "go to anything"
#   symbology::keys::places CMD        ;# CMD gives more places: {ID KIND ROUTE} rows
#
# The global keys are in the table of ztk::shortcut. The help reads that
# table, so a key that a part of the app adds is in the help. A key of the
# table is never a bare letter or a digit: those are the type-ahead of the
# lists.
#
# The regions are the header, the list, the detail, the debug drawer, and
# the status bar. F6 goes to the next region on the screen. A region keeps
# its last focus.

namespace eval symbology::keys {
    # Region -> the frame, and the widget that gets the first focus.
    variable regions {
        header {.hdr .hdr.tabs}
        browse {.body.browse {}}
        detail {.body.detail {}}
        drawer {.body.detail.drawer {}}
        status {.status .status.call}
    }
    # Region -> the last widget with the focus in it.
    variable last {}
    # 1 when the last input was a key.
    variable used 0
    variable escapes {}
    # 1 when the last Escape closed the list of a combobox.
    variable posted 0
    variable sources {}
    # The groups of the help after the global keys.
    variable groups {
        "Lists" {
            {{Up, Down, Left, Right} {Move by one item}}
            {{Home, End} {First or last item of the row, or of a list}}
            {{Ctrl+Home, Ctrl+End} {First or last item}}
            {{PgUp, PgDn} {One screen of rows}}
            {{Letters, digits} {The next ID that starts with the text}}
            {{Enter} {Go to the detail}}
            {{Space} {Select now, with no delay}}
            {{Ctrl+C} {Copy the ID}}
        }
        "Search" {
            {{Down, Enter} {Go to the first match}}
            {{Esc} {Clear the text, then go to the list}}
        }
        "Splitter" {
            {{Left, Right} {Move the splitter by 5 %}}
            {{Home, End} {Go to the limits}}
            {{Enter, Ctrl+0} {Back to 62 %}}
        }
    }
    # The rows of the box "go to anything": {TEXT ROUTE}.
    variable found {}
    variable wanted {}
}

proc symbology::keys::create {} {
    ztk::shortcut add region-next F6 -label "Next region" -command {symbology::keys::Region 1}
    ztk::shortcut add region-prev Shift+F6 -label "Previous region" -command {symbology::keys::Region -1}
    ztk::shortcut add help question -label "Keyboard help" -command symbology::keys::help
    ztk::shortcut add goto Primary+K -label "Go to anything" -command symbology::keys::goto
    ztk::shortcut add copy-link Primary+L -label "Copy the link" -command symbology::browse::CopyLink
    ztk::shortcut add view-back Alt+Left -label "Previous view" -command symbology::history::back
    ztk::shortcut add view-forward Alt+Right -label "Next view" -command symbology::history::forward
    ztk::shortcut add ground-next F4 -label "Next ground" -command {symbology::keys::Ground 1}
    ztk::shortcut add ground-prev Shift+F4 -label "Previous ground" -command {symbology::keys::Ground -1}
    ztk::tooltip .body.detail.head.copy [ztk::shortcut tip copy-link]

    # ztk::shortcut gives Escape to a text field. After the field, the key
    # comes here. The key that closes the list of a combobox goes no
    # further, so the class binding first keeps the state of the list.
    bind TCombobox <Key-Escape> "set symbology::keys::posted \[%W instate pressed\]
[bind TCombobox <Key-Escape>]"
    bind all <Key-Escape> {+symbology::keys::FieldEscape %W}
    bind all <FocusIn> {+symbology::keys::Remember %W}
    # A tab list shows its focus after a key, not after a click.
    # The tag of the window comes before "all", where Tab moves the focus.
    bind . <Key> {+symbology::keys::Used 1}
    bind . <ButtonPress> {+symbology::keys::Used 0}
    bind TNotebook <FocusIn> {+symbology::keys::Tabs %W}
    bind TNotebook <Key> {+symbology::keys::Used 1; symbology::keys::Tabs %W}
    bind TNotebook <ButtonPress-1> {+symbology::keys::Used 0; symbology::keys::Tabs %W}
    # A value of a list is no text to edit, so it shows no text selection.
    bind TCombobox <<ComboboxSelected>> {+after idle {catch {%W selection clear}}}
    bind TCombobox <FocusIn> {+after idle {catch {%W selection clear}}}

    menu .menubar.go -tearoff 0
    .menubar insert end cascade -label Go -menu .menubar.go -underline 0
    foreach action {view-back view-forward goto copy-link} {
        .menubar.go add command -label [lindex [ztk::shortcut list $action] 2] \
            -accelerator [ztk::shortcut accelerator $action] \
            -command [list ztk::shortcut invoke $action]
    }
    menu .menubar.help -tearoff 0
    .menubar insert end cascade -label Help -menu .menubar.help -underline 0
    .menubar.help add command -label "Keyboard help" \
        -accelerator [ztk::shortcut accelerator help] -command symbology::keys::help
}

# ---- the regions ---------------------------------------------------------------

# The region of a widget. The drawer is inside the detail, so the longest
# frame wins.
proc symbology::keys::Of {w} {
    variable regions
    set out {}
    set n 0
    dict for {name spec} $regions {
        set f [lindex $spec 0]
        if {($w eq $f || [string match $f.* $w]) && [string length $f] > $n} {
            set out $name
            set n [string length $f]
        }
    }
    return $out
}

# KEYS is 1 after a key, and 0 after a click.
proc symbology::keys::Used {keys} {
    variable used $keys
}
proc symbology::keys::Tabs {w} {
    variable used
    ztk::class $w [expr {$used ? "add" : "remove"}] keys
}

proc symbology::keys::Remember {w} {
    variable last
    set r [Of $w]
    if {$r ne ""} {dict set last $r $w}
}

# The first widget in W that Tab reaches, or "".
proc symbology::keys::First {w} {
    if {![winfo exists $w] || ![winfo ismapped $w]} {return ""}
    set f [tk_focusNext $w]
    if {[string match $w.* $f]} {return $f}
    return ""
}

proc symbology::keys::region {name} {
    variable regions
    variable last
    lassign [dict get $regions $name] frame first
    if {![winfo viewable $frame]} {return 0}
    if {$name eq "browse" && [symbology::browse::widget [symbology::state::get tab]] ne ""} {return [symbology::browse::focus]}
    if {[dict exists $last $name]} {
        set w [dict get $last $name]
        if {[winfo exists $w] && [winfo viewable $w] && [Of $w] eq $name} {
            focus $w
            return 1
        }
    }
    if {$first ne "" && ![winfo viewable $first]} {set first ""}
    if {$first eq "" && $name eq "detail"} {
        # The pages, or the widget in their place, come before the buttons
        # of the head.
        foreach w {.body.detail.pages .body.detail.token} {
            if {[winfo viewable $w]} {
                set first [expr {[winfo class $w] eq "TNotebook" ? $w : [First $w]}]
                break
            }
        }
    }
    if {$first eq ""} {set first [First $frame]}
    if {$first eq "" || [Of $first] ne $name} {return 0}
    focus $first
    return 1
}

proc symbology::keys::Region {dir} {
    variable regions
    set names [dict keys $regions]
    set n [llength $names]
    set i [lsearch -exact $names [Of [focus]]]
    if {$i < 0} {set i [expr {$dir > 0 ? -1 : 0}]}
    for {set k 1} {$k <= $n} {incr k} {
        if {[region [lindex $names [expr {($i + $k * $dir + $n * $n) % $n}]]]} return
    }
}

# The focus after an action that opens an item or closes a message: the
# list, else the detail, else the header. A wide detail stays wide.
proc symbology::keys::land {} {
    foreach name {browse detail header} {
        if {[region $name]} return
    }
}

# A focus widget that hides gives the focus to its region, else to the
# list, else to the header.
proc symbology::keys::settle {} {
    set f [focus]
    if {$f eq "" || $f eq "." || ![winfo exists $f] || [winfo viewable $f]} return
    set r [Of $f]
    if {$r eq "drawer"} {set r detail}
    if {$r eq "" || ![region $r]} land
}

# ---- Escape ---------------------------------------------------------------------

proc symbology::keys::onescape {cmd} {
    variable escapes
    lappend escapes $cmd
}

# The first of these that applies: a command of onescape, the end of the
# wide detail, and the way from another region back to the list. The
# search, the sheets, and the menus use the key before this. The selection
# stays.
proc symbology::keys::escape {} {
    variable escapes
    foreach cmd $escapes {
        if {[uplevel #0 $cmd]} return
    }
    if {[symbology::splitter::wide .body.split]} {
        symbology::shell::Wide
        return
    }
    if {[Of [focus]] ne "browse"} {region browse}
}

proc symbology::keys::FieldEscape {w} {
    if {![winfo exists $w] || [winfo toplevel $w] ne "."} return
    variable posted
    set open $posted
    set posted 0
    if {$open} return
    if {[winfo class $w] in {TEntry TSpinbox TCombobox Entry Spinbox Text}} escape
}

# ---- the ground -----------------------------------------------------------------

# The grounds in order: the usual ground of the item, then the six.
proc symbology::keys::Ground {dir} {
    set tokens [list usual {*}[lmap g [symbology::ground list] {dict get $g token}]]
    set i [lsearch -exact $tokens [symbology::state::get ground]]
    set t [lindex $tokens [expr {($i + $dir + [llength $tokens]) % [llength $tokens]}]]
    symbology::state::set ground $t
    symbology::state::set status [expr {$t eq "usual" ? "Ground: the usual ground of the item."
        : "Ground: [symbology::ground label $t]."}]
}

# ---- the sheets -----------------------------------------------------------------

# A sheet over the window: a toplevel with the grab. The focus goes back
# to its old place at the end.
proc symbology::keys::Sheet {w title} {
    variable back
    set back($w) [focus]
    toplevel $w
    ztk::class $w add sheet
    wm withdraw $w
    wm title $w $title
    wm transient $w .
    wm protocol $w WM_DELETE_WINDOW [list symbology::keys::Shut $w]
    bind $w <Key-Escape> "[list symbology::keys::Shut $w]; break"
}

proc symbology::keys::Show {w width height first} {
    set width [expr {min($width, [winfo width .] - 16)}]
    set height [expr {min($height, [winfo height .] - 16)}]
    set x [expr {[winfo rootx .] + ([winfo width .] - $width) / 2}]
    set y [expr {[winfo rooty .] + ([winfo height .] - $height) / 3}]
    wm geometry $w ${width}x$height+$x+$y
    wm deiconify $w
    update idletasks
    catch {grab set $w}
    focus -force $first
}

proc symbology::keys::Shut {w {return 1}} {
    variable back
    if {![winfo exists $w]} return
    grab release $w
    destroy $w
    if {!$return} return
    if {[winfo exists $back($w)] && [winfo viewable $back($w)]} {
        focus -force $back($w)
    } else {
        focus -force .
        land
    }
}

proc symbology::keys::group {name rows} {
    variable groups
    dict set groups $name $rows
}

# The groups of the help: {NAME {{KEYS LABEL} ...} ...}.
proc symbology::keys::Groups {} {
    variable groups
    set rows {}
    foreach row [ztk::shortcut list] {
        lassign $row action keys label
        set text [ztk::shortcut accelerator $action]
        if {$text ne ""} {lappend rows [list $text $label]}
    }
    return [dict merge [dict create "Global" $rows] $groups]
}

proc symbology::keys::help {} {
    set w .help
    if {[winfo exists $w]} {
        Shut $w
        return
    }
    Sheet $w "Keyboard help"
    frame $w.top -borderwidth 0
    ttk::label $w.top.title -text "Keyboard help"
    ztk::class $w.top.title add id
    ttk::button $w.top.close -text "Close" -command [list symbology::keys::Shut $w]
    pack $w.top.title -side left
    pack $w.top.close -side right
    pack $w.top -side top -fill x -padx 16 -pady {12 8}
    ttk::treeview $w.keys -columns label -selectmode browse -show tree
    ztk::accessible $w.keys -name "The keys of the app"
    $w.keys column #0 -width 190 -stretch 0
    $w.keys column label -width 260 -stretch 1
    set g 0
    dict for {name rows} [Groups] {
        $w.keys insert {} end -id g$g -text $name -open 1 -tags group
        foreach row $rows {
            $w.keys insert g$g end -text [lindex $row 0] -values [list [lindex $row 1]]
        }
        incr g
    }
    $w.keys tag configure group -font TkHeadingFont
    pack $w.keys -side top -fill both -expand 1 -padx 16 -pady {0 16}
    bind $w <Key-question> "[list symbology::keys::Shut $w]; break"
    $w.keys selection set g0
    $w.keys focus g0
    Show $w 560 640 $w.keys
}

# ---- go to anything --------------------------------------------------------------

proc symbology::keys::places {cmd} {
    variable sources
    lappend sources $cmd
}

proc symbology::keys::goto {} {
    variable wanted
    set w .goto
    if {[winfo exists $w]} return
    Sheet $w "Go to anything"
    set wanted {}
    ttk::entry $w.text -textvariable symbology::keys::wanted \
        -placeholder "An ID, a description, or a link"
    ztk::accessible $w.text -name "Go to" -description "Down and Up choose a result. Enter goes to it."
    ttk::treeview $w.list -columns kind -selectmode browse -show tree -height 10 -takefocus 0 \
        -emptytext "No item matches."
    ztk::accessible $w.list -name "Results"
    $w.list column #0 -width 330 -stretch 1
    $w.list column kind -width 110 -stretch 0
    pack $w.text -side top -fill x -padx 16 -pady {16 8}
    pack $w.list -side top -fill both -expand 1 -padx 16 -pady {0 16}
    trace add variable symbology::keys::wanted write symbology::keys::Find
    bind $w.text <Destroy> {trace remove variable symbology::keys::wanted write symbology::keys::Find}
    bind $w.text <Key-Down> {symbology::keys::Choose 1; break}
    bind $w.text <Key-Up> {symbology::keys::Choose -1; break}
    bind $w.text <Key-Return> {symbology::keys::Go; break}
    bind $w.list <Double-ButtonPress-1> {symbology::keys::Go; break}
    Find
    Show $w 480 400 $w.text
}

# The first 10 places for the text, the best of each kind first.
proc symbology::keys::Find {args} {
    variable wanted
    variable sources
    variable found
    set found {}
    set text [string trim $wanted]
    set rows {}
    if {[string index $text 0] eq "#"} {
        lappend rows [list $text link $text]
    } elseif {$text ne ""} {
        set order 0
        foreach row [concat [symbology::browse::Places $text] \
                {*}[lmap cmd $sources {uplevel #0 [list {*}$cmd $text]}]] {
            lassign $row id kind route desc
            set rank [Rank $text $id $desc]
            if {$rank >= 0} {lappend ranked [list $rank [incr order] $row]}
        }
        if {[info exists ranked]} {
            foreach r [lrange [lsort -integer -index 0 [lsort -integer -index 1 $ranked]] 0 9] {
                lappend rows [lindex $r 2]
            }
        }
    }
    .goto.list delete [.goto.list children {}]
    set i 0
    foreach row $rows {
        lassign $row id kind route desc
        lappend found $route
        .goto.list insert {} end -id r$i -text [string trim "$id  $desc"] -values [list $kind]
        incr i
    }
    if {$i} {
        .goto.list selection set r0
        .goto.list focus r0
    }
}

# The rank of a place, as in search.tcl: 0 the ID, 1 the start of the ID,
# 2 a part of the ID, 4 the description, or -1.
proc symbology::keys::Rank {text id desc} {
    set t [string tolower $text]
    set i [string first $t [string tolower $id]]
    if {[string equal -nocase $t $id]} {return 0}
    if {$i == 0} {return 1}
    if {$i > 0} {return 2}
    if {[string first $t [string tolower $desc]] >= 0} {return 4}
    return -1
}

proc symbology::keys::Choose {dir} {
    set rows [.goto.list children {}]
    if {![llength $rows]} return
    set i [expr {[lsearch -exact $rows [.goto.list focus]] + $dir}]
    set row [lindex $rows [expr {max(0, min($i, [llength $rows] - 1))}]]
    .goto.list selection set [list $row]
    .goto.list focus $row
    .goto.list see $row
    ztk::announce "[.goto.list item $row -text], [lindex [.goto.list item $row -values] 0]"
}

proc symbology::keys::Go {} {
    variable found
    set row [lindex [.goto.list selection] 0]
    if {$row eq ""} return
    set route [lindex $found [string range $row 1 end]]
    Shut .goto 0
    focus -force .
    symbology::history::open $route
    update idletasks
    land
}
