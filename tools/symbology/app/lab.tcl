# The feature editor: the Lab tab of the symbology app.
#
#   symbology::lab::create            ;# the shell calls it once
#   symbology::lab::open CLASS ?PRESET? ;# edits a class, or a preset of it
#   symbology::lab::result            ;# the last good result of the engine
#   symbology::lab::busy              ;# 1 while an edit waits for its result
#   symbology::lab::presetof KIND ID  ;# {PRESET FEATURE} that draws an item, or ""
#
# The browse pane has the S-57 classes in groups, and the presets below
# their class. The detail pane has the features at one place, the form of
# the selected feature, and the result:
#
#   .bar     undo, redo, reset, the ground, and the zoom
#   .stack   one button for each feature, and the controls to add and remove
#   .rows    one row for each attribute of the class, set or not
#   .well    the picture of the features over their ground
#   .out     the instructions of the rules, and the S-101 class with its
#            attributes
#
# The form is made from engine::attributes: the input of a row fits the
# type of the attribute. Each edit changes the model (labmodel.tcl), and the
# rules run 120 ms after the last edit. A bad value shows its fault below
# the field, and the picture stays as it was. The marks in the lists show
# what the last edit changed: each instruction list is compared with the
# list before the edit.
#
# The model has undo and redo. The state keys "item" and "preset" have the
# class and the preset, so a link opens the editor. The ground follows the
# state key "ground". The state key "mariner" has the mariner settings that
# are not at their default.
#
# In idle time after a result, labeffect.tcl runs the rules for the other
# values of each attribute. A row then says when its attribute changes the
# drawing only with something else, or not at all.
#
# <<LabResult>> goes to the window after each good result.

namespace eval symbology::lab {
    variable B .body.browse.lab
    variable D .body.detail.lab
    # 1 after the first show: the widgets are there.
    variable built 0
    # Acronym -> the text of its input, for the selected feature. A write
    # is an edit, except while `filling` is 1.
    variable V
    array set V {}
    variable filling 0
    # Class -> its dict of engine::attributes. Acronym -> its dict of
    # engine::attribute.
    variable schema {}
    variable byhand {}
    # The acronyms of the form, in order, and the input widget of each.
    variable shown {}
    variable inputs {}
    # Feature -> the acronyms that a person added by hand.
    variable extra {}
    # The timers, and the delays in ms: the run after an edit, the fault
    # after a key, and the open after a move in the list.
    variable timer {}
    variable faulttimer {}
    variable opentimer {}
    variable drawtimer {}
    variable delay 120
    variable faultdelay 600
    variable opendelay 150
    # {ID ACRONYM TEXT} of each bad value.
    variable faults {}
    # The last good result, its description and mariner settings, and the
    # result before the last edit.
    variable good {}
    variable ran {}
    variable base {}
    variable step {}
    # The key of the picture in the well, and the size of the well.
    variable drawn {}
    variable zoom 14
    # The size of the picture: 2 draws each symbol two times as large.
    variable size 1
    variable geometry P
    variable current f1
    variable filter {}
    # KIND ID -> {PRESET FEATURE}, and the presets that are not read yet.
    variable index {}
    variable todo {}
    variable typed {}
    variable typedat 0
    # The colours of the attribute COLOUR, for the chips.
    variable paints {
        1 #ffffff 2 #000000 3 #d62828 4 #2e9e44 5 #2a5fd0 6 #f2c200
        7 #8a8a8a 8 #8a5a2b 9 #ffbf00 10 #7b3fc4 11 #f07c14 12 #c8379b 13 #f4a6c0
    }
    variable zooms {8 18}
    # What each attribute does to the drawing (labeffect.tcl): the answer
    # for the selected feature, the key of the answer, the timer, and the
    # delay in ms after a result.
    variable effects {}
    variable effectkey {}
    variable effecttimer {}
    variable effectdelay 300
    # The rows below "Not set", and 1 after their sort. The sort is one time
    # for each form, with its first result, so that no later answer moves a
    # row.
    variable unset {}
    variable sorted 0
}

# ---- the panes ------------------------------------------------------------------

proc symbology::lab::create {} {
    variable B
    variable D
    frame $B -borderwidth 0
    ztk::class $B add labbrowse
    frame $D -borderwidth 0
    ztk::class $D add lab
    symbology::shell::mount browse $B lab
    symbology::shell::mount whole $D lab
    ztk::style add [app::text lab.css]

    ztk::shortcut add lab-undo Primary+Z -label "Undo" -command {symbology::lab::Undo undo}
    ztk::shortcut add lab-redo {Shift+Primary+Z Primary+Y} -label "Redo" \
        -command {symbology::lab::Undo redo}
    # An input has an undo of its own for its text. The undo of the editor
    # is in its place, so that one key undoes each kind of edit.
    foreach {action what} {lab-undo undo lab-redo redo} {
        foreach seq [ztk::shortcut sequence $action] {
            bind LabInput $seq "symbology::lab::Undo $what; break"
        }
    }
    # Escape goes back to the list. An open list of a combobox closes first.
    bind LabInput <Key-Escape> {
        if {[winfo class %W] ne "TCombobox" || ![%W instate pressed]} {
            if {[symbology::lab::Escape]} break
        }
    }
    bind LabInput <Control-Delete> {symbology::lab::ClearFocus %W; break}
    bind LabInput <Key-Return> {set symbology::lab::jump {}; symbology::lab::Now}
    # A row out of the view is not mapped, and Tab does not go to a widget
    # that is not mapped. So the form has its own order.
    bind LabInput <Key-Tab> {if {[symbology::lab::Tab %W 1]} break}
    bind LabInput <Shift-Key-Tab> {if {[symbology::lab::Tab %W -1]} break}
    bind LabInput <FocusOut> {symbology::lab::Leave}
    # A list field takes no text. A key goes to the first value that starts
    # with the typed code or name.
    bind LabInput <Key> {if {[symbology::lab::Jump %W %A %s]} break}
    # The wheel scrolls the form. It does not change the value of an input
    # under the pointer.
    bind LabInput <MouseWheel> {symbology::lab::Wheel %D; break}

    ttk::button .body.detail.head.lab -text "Open in the Lab" -command symbology::lab::FromItem
    ztk::tooltip .body.detail.head.lab "Edit a feature that draws this item"

    trace add variable symbology::lab::V write symbology::lab::Edited
    foreach key {tab item preset} {
        symbology::state::on $key symbology::lab::StateChanged
    }
    symbology::state::on ground symbology::lab::GroundChanged
    symbology::state::on palette symbology::lab::DrawSoon
    symbology::state::on mariner symbology::lab::MarinerChanged
    # The parts of the shell that read the keys: Escape, and the box "go to
    # anything".
    if {[namespace exists ::symbology::keys]} {
        symbology::keys::onescape symbology::lab::Escape
        symbology::keys::places symbology::lab::Places
    }
    StateChanged tab [symbology::state::get tab]
}

# The classes and the presets that match a text, as places: {ID KIND ROUTE
# TEXT}.
proc symbology::lab::Places {text} {
    set text [string tolower [string trim $text]]
    set out {}
    dict for {group rows} [symbology::labdata classes] {
        foreach row $rows {
            lassign $row class name
            if {[Match $text "$class $name"]} {
                lappend out [list $class class [symbology::route of [dict create tab lab item $class]] $name]
            }
            foreach p [symbology::labdata presets $class] {
                set title [dict get [symbology::labdata preset $p] title]
                if {[Match $text $title]} {
                    lappend out [list $class preset \
                        [symbology::route of [dict create tab lab item $class preset $p]] $title]
                }
            }
        }
    }
    return $out
}

proc symbology::lab::Build {} {
    variable built
    if {$built} return
    set built 1
    Browse
    Page
}

# The list: the groups, the classes, and the presets.
proc symbology::lab::Browse {} {
    variable B
    ttk::treeview $B.list -show tree -selectmode browse -takefocus 1
    ztk::class $B.list add sidebar
    ztk::accessible $B.list -name "The S-57 classes and the presets"
    ttk::scrollbar $B.bar -orient vertical -takefocus 0 -command [list $B.list yview]
    $B.list configure -yscrollcommand [list $B.bar set]
    pack $B.bar -side right -fill y
    pack $B.list -side left -fill both -expand 1
    List
    bind $B.list <<TreeviewSelect>> symbology::lab::Picked
    bind $B.list <Key-Return> {symbology::lab::OpenNow; symbology::lab::FocusForm; break}
    bind $B.list <Key> {if {[symbology::lab::TypeAhead %A %s]} break}
    bind .hdr.search <KeyRelease> {+symbology::lab::Search}
}

# Fills the list. TEXT keeps the classes and the presets that match. The
# selection stays on its row, when the row is there again.
proc symbology::lab::List {{text ""}} {
    variable B
    set t $B.list
    set row [lindex [$t selection] 0]
    $t delete [$t children {}]
    set text [string tolower [string trim $text]]
    set n 0
    dict for {group rows} [symbology::labdata classes] {
        set g "g:$group"
        set hits {}
        foreach row $rows {
            lassign $row class name
            set presets {}
            foreach p [symbology::labdata presets $class] {
                set title [dict get [symbology::labdata preset $p] title]
                if {$text eq "" || [Match $text "$class $name"] || [Match $text $title]} {
                    lappend presets $p $title
                }
            }
            if {$text eq "" || [Match $text "$class $name"] || [llength $presets]} {
                lappend hits $class $name $presets
            }
        }
        if {![llength $hits]} continue
        $t insert {} end -id $g -text $group \
            -open [expr {$text ne "" || $n == 0}]
        incr n
        foreach {class name presets} $hits {
            $t insert $g end -id c:$class -text "$class  $name" -open [expr {$text ne "" || $class eq "LIGHTS"}]
            foreach {p title} $presets {$t insert c:$class end -id p:$p -text $title}
            if {[llength $presets]} {$t insert c:$class end -id n:$class -text "No values"}
        }
    }
    if {$n == 0} {$t configure -emptytext "No class and no preset matches \"$text\"."}
    if {$row ne "" && [$t exists $row]} {RevealRow $row} else Reveal
}

# The words of a text that a person typed. The text is not a Tcl list: it
# can have a quotation mark or a brace.
proc symbology::lab::Words {text} {
    return [regexp -all -inline {\S+} $text]
}

proc symbology::lab::Match {text in} {
    foreach word [Words $text] {
        if {[string first $word [string tolower $in]] < 0} {return 0}
    }
    return 1
}

proc symbology::lab::Search {} {
    if {[symbology::state::get tab] ne "lab"} return
    set text [.hdr.search get]
    if {$text eq $symbology::lab::filter} return
    set symbology::lab::filter $text
    List $text
}

# The row of the open preset or class gets the selection. With no such row,
# no row has it.
proc symbology::lab::Reveal {} {
    variable B
    if {![symbology::labmodel::ready]} return
    set class [symbology::labmodel::get class]
    set preset [symbology::labmodel::get preset]
    set row [expr {$preset ne "none" ? "p:$preset" : [$B.list exists n:$class] ? "n:$class" : "c:$class"}]
    if {[$B.list exists $row]} {
        RevealRow $row
    } elseif {[llength [$B.list selection]]} {
        $B.list selection set {}
    }
}

proc symbology::lab::RevealRow {row} {
    variable B
    if {[$B.list selection] ne [list $row]} {$B.list selection set [list $row]}
    $B.list focus $row
    $B.list see $row
}

proc symbology::lab::TypeAhead {char state} {
    variable B
    variable typed
    variable typedat
    if {![string is alnum -strict $char] || ($state & 4)} {return 0}
    set now [clock milliseconds]
    if {$now - $typedat > 700} {set typed {}}
    set typedat $now
    append typed [string toupper $char]
    dict for {group rows} [symbology::labdata classes] {
        foreach row $rows {
            set class [lindex $row 0]
            if {[string match $typed* $class] && [$B.list exists c:$class]} {
                $B.list selection set [list c:$class]
                $B.list focus c:$class
                $B.list see c:$class
                return 1
            }
        }
    }
    return 1
}

# <<TreeviewSelect>> comes from a pick of a person, and also from Reveal and
# from List. OpenPicked compares the row with the open feature, so only a
# pick of another class or preset opens.
proc symbology::lab::Picked {} {
    variable opentimer
    variable opendelay
    after cancel $opentimer
    set opentimer [after $opendelay symbology::lab::OpenPicked]
}

# Opens the class or the preset of the selected row. The row keeps the
# selection: the arrow keys go on from there. The row of the open class, and
# the row of the open preset, open nothing: the edits stay.
proc symbology::lab::OpenPicked {} {
    variable B
    variable opentimer
    after cancel $opentimer
    set opentimer {}
    set row [lindex [$B.list selection] 0]
    set name [string range $row 2 end]
    set class $name
    set preset {}
    switch -glob -- $row {
        c:* {}
        n:* {set preset none}
        p:* {
            set class [dict get [symbology::labdata preset $name] class]
            set preset $name
        }
        default return
    }
    if {[symbology::labmodel::ready] && $class eq [symbology::labmodel::get class]
            && $preset in [list {} [symbology::labmodel::get preset]]} return
    Start $class $preset
}

# Opens a pick that waits for its delay.
proc symbology::lab::OpenNow {} {
    variable opentimer
    if {$opentimer ne ""} OpenPicked
}

# The detail: a bar with undo, the ground, and the zoom; the features at
# the place; the form on the left, and the result on the right.
proc symbology::lab::Page {} {
    variable D
    variable zooms
    frame $D.bar -borderwidth 0
    ztk::class $D.bar add labbar
    foreach {name text command tip} {
        undo Undo {symbology::lab::Undo undo} lab-undo
        redo Redo {symbology::lab::Undo redo} lab-redo
        reset Reset symbology::lab::Reset {}
    } {
        ttk::button $D.bar.$name -text $text -command $command
        ztk::tooltip $D.bar.$name [expr {$tip eq "" ? "Back to the values of the start" : [ztk::shortcut tip $tip]}]
    }
    ttk::label $D.bar.groundlabel -text "Ground"
    ttk::combobox $D.bar.ground -state readonly -width 20 \
        -values [concat [list "Usual ground"] [lmap g [symbology::ground list] {
            symbology::ground label [dict get $g token]
        }]]
    ztk::accessible $D.bar.ground -name "The ground below the feature"
    ztk::tooltip $D.bar.ground "The ground below the feature (F4)"
    bind $D.bar.ground <<ComboboxSelected>> symbology::lab::GroundPicked
    ttk::label $D.bar.zoomlabel -text "Zoom"
    ttk::spinbox $D.bar.zoom -from [lindex $zooms 0] -to [lindex $zooms 1] -increment 1 \
        -width 3 -textvariable symbology::lab::zoom
    ztk::accessible $D.bar.zoom -name "Zoom"
    trace add variable symbology::lab::zoom write {symbology::lab::DrawSoon}
    ttk::label $D.bar.sizelabel -text "Size \u00d7"
    ttk::spinbox $D.bar.size -from 1 -to 4 -increment 1 -width 2 \
        -textvariable symbology::lab::size
    ztk::accessible $D.bar.size -name "Size of the picture"
    ztk::tooltip $D.bar.size "Draws the symbols, the lines, and the text larger"
    trace add variable symbology::lab::size write {symbology::lab::DrawSoon}

    frame $D.stack -borderwidth 0
    ztk::class $D.stack add labbar
    frame $D.stack.list -borderwidth 0
    ztk::class $D.stack.list add labstack
    ztk::accessible $D.stack.list -name "The features at this place" -role radiogroup
    ttk::combobox $D.stack.add -placeholder "Add a feature" -width 18
    ztk::class $D.stack.add add labadd
    ztk::accessible $D.stack.add -name "Add a related feature" \
        -description "Pick a class, or type the acronym of a class and press Enter."
    ztk::tooltip $D.stack.add "Add a related feature: pick a class, or type an acronym and press Enter"
    bind $D.stack.add <<ComboboxSelected>> symbology::lab::AddFeature
    bind $D.stack.add <Key-Return> {symbology::lab::AddFeature; break}
    ttk::button $D.stack.remove -text "Remove" -command symbology::lab::RemoveFeature
    ztk::tooltip $D.stack.remove "Remove the selected feature (Del)"
    frame $D.stack.geo -borderwidth 0
    ztk::accessible $D.stack.geo -name "Geometry" -role radiogroup

    frame $D.main -borderwidth 0
    ztk::class $D.main add labmain
    frame $D.main.left -borderwidth 0
    ztk::class $D.main.left add lableft
    frame $D.main.right -borderwidth 0
    ztk::class $D.main.right add labright

    set f $D.main.left.find
    frame $f -borderwidth 0
    ztk::class $f add labbar
    ttk::entry $f.text -placeholder "Find an attribute" -width 14
    ztk::accessible $f.text -name "Find an attribute"
    bind $f.text <KeyRelease> symbology::lab::Find
    ttk::entry $f.hand -placeholder "Add by acronym" -width 12
    ztk::accessible $f.hand -name "Add an attribute by its acronym"
    ztk::tooltip $f.hand "Add any S-57 attribute to the form, such as SORIND"
    bind $f.hand <Key-Return> {symbology::lab::AddAttribute; break}
    ttk::button $f.add -text "Add" -command symbology::lab::AddAttribute

    frame $D.main.left.rows -borderwidth 0
    ztk::class $D.main.left.rows add labrows
    ztk::accessible $D.main.left.rows -name "The attributes" -role form

    set r $D.main.right
    frame $r.well -borderwidth 0
    ztk::class $r.well add labwell
    pack propagate $r.well 0
    ttk::label $r.well.pic -anchor center
    ztk::accessible $r.well.pic -role img -name "The picture of the features"
    pack $r.well.pic -expand 1
    bind $r.well <Configure> symbology::lab::DrawSoon
    image create photo symbology::lab::photo
    $r.well.pic configure -image symbology::lab::photo

    ttk::label $r.note -text "" -anchor w -justify left
    ztk::class $r.note add labnote
    ztk::accessible $r.note -role status
    Wrap $r.note

    ttk::notebook $r.out -takefocus 1
    ztk::class $r.out add labout
    ztk::accessible $r.out -name "The result of the rules"
    foreach {page label} {instructions Instructions s101 {S-101 feature}} {
        set f $r.out.$page
        frame $f -borderwidth 0
        ttk::treeview $f.tree -show tree -columns {value mark} -selectmode browse -takefocus 1
        ztk::accessible $f.tree -name $label
        $f.tree column #0 -width 160 -minwidth 90 -stretch 1
        $f.tree column value -width 110 -minwidth 50 -stretch 1
        $f.tree column mark -width 84 -minwidth 40 -stretch 0
        ttk::scrollbar $f.bar -orient vertical -takefocus 0 -command [list $f.tree yview]
        $f.tree configure -yscrollcommand [list $f.bar set]
        pack $f.bar -side right -fill y
        pack $f.tree -side left -fill both -expand 1
        $r.out add $f -text $label
    }
    Tags
    bind . <<SchemeChanged>> {+symbology::lab::Tags}
    bind $D <Configure> {if {"%W" eq $symbology::lab::D} {symbology::lab::Shape %w %h}}
}

# Breaks the text of a label at the width that it gets.
proc symbology::lab::Wrap {w {pad 16}} {
    bind $w <Configure> [string map [list PAD $pad] {
        if {%w > 60} {%W configure -wraplength [expr {%w - PAD}]}
    }]
}

# The name of the engine call and its time, for the status bar. The text
# of a description is too long for it.
proc symbology::lab::Timed {name args} {
    set t0 [clock microseconds]
    set code [catch $args result opts]
    set symbology::shell::lastcall [list $name [expr {([clock microseconds] - $t0) / 1000.0}]]
    symbology::shell::ShowCall
    return -options $opts $result
}

# One column in a narrow pane. In a low pane, below the open drawer, the
# picture gets the room of the result lists: the drawer has the
# instructions.
proc symbology::lab::Shape {w h} {
    variable D
    ztk::class $D.main [expr {$w < 620 ? "add" : "remove"}] narrow
    ztk::class $D.main.right.out [expr {$h < 400 ? "add" : "remove"}] gone
}

# The colours of the marks. A tag of a treeview has no CSS.
proc symbology::lab::Tags {} {
    variable D
    set c [symbology::theme colors [app::theme]]
    foreach page {instructions s101} {
        set t $D.main.right.out.$page.tree
        $t tag configure mark -background [dict get $c --warn-soft] -foreground [dict get $c --warn]
        $t tag configure head -foreground [dict get $c --accent]
        $t tag configure removed -foreground [dict get $c --muted]
    }
}

# ---- open ------------------------------------------------------------------------

# Edits a preset of the class. With no preset, the first one of the class
# opens. The preset "none" is one feature with no values, and a class with
# no preset opens with it. The list goes to the row of it.
proc symbology::lab::open {class {preset {}}} {
    variable opentimer
    after cancel $opentimer
    set opentimer {}
    Start $class $preset
    Reveal
}

# Edits a preset of the class. The selection of the list stays as it is.
proc symbology::lab::Start {class preset} {
    variable extra
    variable zoom
    variable good
    variable ran
    variable base
    variable step
    if {$preset ni {{} none} && ([catch {symbology::labdata preset $preset} p] || [dict get $p class] ne $class)} {
        symbology::state::set status "No preset [string range $preset 0 40] of the class $class."
        set preset {}
    }
    if {[symbology::labdata class $class] eq "" && [catch {engine::attributes $class} err]} {
        symbology::state::set status "No S-57 class [string range $class 0 40]."
        set class LIGHTS
        set preset light-all-around
    }
    if {$preset eq ""} {set preset [lindex [concat [symbology::labdata presets $class] none] 0]}
    Build
    if {$preset ne "none"} {
        symbology::labmodel::open $preset
    } else {
        symbology::labmodel::blank $class
    }
    if {[symbology::state::get ground] ne "usual"} {
        symbology::labmodel::ground [symbology::state::get ground]
    }
    set extra {}
    set good {}
    set ran {}
    set base {}
    set step {}
    EffectStop
    set zoom [symbology::labmodel::get zoom]
    if {[symbology::state::get tab] eq "lab"} {
        symbology::state::set item $class
        symbology::state::set preset $preset
    }
    Refresh 1
    Now
}

# The first show, and a link: the class and the preset of the state.
proc symbology::lab::StateChanged {key value} {
    if {[symbology::state::get tab] ne "lab"} {
        EffectStop
        Offer
        return
    }
    pack forget .body.detail.head.lab
    Build
    # One action can change more than one key.
    after cancel symbology::lab::Follow
    after idle symbology::lab::Follow
}

proc symbology::lab::Follow {} {
    if {[symbology::state::get tab] ne "lab"} return
    set class [symbology::state::get item]
    set preset [symbology::state::get preset]
    if {[symbology::labmodel::ready] && $class in [list {} [symbology::labmodel::get class]]
            && $preset in [list {} [symbology::labmodel::get preset]]} {
        symbology::state::set item [symbology::labmodel::get class]
        symbology::state::set preset [symbology::labmodel::get preset]
        Head
        DrawSoon
        EffectSoon
        return
    }
    if {$class eq ""} {
        set class LIGHTS
        if {$preset eq ""} {set preset light-sectors}
    }
    open $class $preset
}

proc symbology::lab::Head {} {
    set class [symbology::labmodel::get class]
    set preset [symbology::labmodel::get preset]
    set name [dict get [concat {name {}} [symbology::labdata class $class]] name]
    if {$preset ne "none"} {
        set title [dict get [symbology::labdata preset $preset] title]
        set text "$class, [string tolower $name 0 0]. Change a value, and the S-101 rules draw it again."
    } else {
        set title "$class  $name"
        set text "Set the attributes, and the S-101 rules draw the feature."
    }
    .body.detail.head.id configure -text $title
    .body.detail.head.desc configure -text $text
}

# ---- the features at the place ----------------------------------------------------

# Shows the model. With FORM, the form is made again.
proc symbology::lab::Refresh {{form 0}} {
    variable current
    variable geometry
    Head
    set sel [symbology::labmodel::get sel]
    if {$sel ne $current} {set form 1}
    set current $sel
    Stack
    set f [symbology::labmodel::feature $sel]
    set geometry [dict get $f prim]
    if {$form} {Form} else {Fill}
    Buttons
}

proc symbology::lab::Short {f} {
    set class [dict get $f class]
    set attrs [dict get $f attrs]
    set text $class
    if {[dict get $f id] eq "below"} {set text "Below: $class"}
    if {$class eq "LIGHTS" && [dict exists $attrs COLOUR]} {
        set names [lmap c [split [dict get $attrs COLOUR] ,] {Meaning LIGHTS COLOUR $c}]
        append text " [join $names {, }]"
    } elseif {[dict exists $attrs DRVAL1]} {
        append text " [dict get $attrs DRVAL1]"
        if {[dict exists $attrs DRVAL2]} {append text " to [dict get $attrs DRVAL2]"}
        append text " m"
    }
    return $text
}

proc symbology::lab::Stack {} {
    variable D
    variable faults
    set s $D.stack.list
    set focus [focus]
    foreach w [winfo children $s] {
        if {[symbology::labmodel::feature [string range [winfo name $w] 2 end]] eq ""} {destroy $w}
    }
    foreach f [symbology::labmodel::features] {
        set id [dict get $f id]
        set w $s.b_$id
        if {![winfo exists $w]} {
            ttk::radiobutton $w -style Toolbutton -variable symbology::lab::current -value $id \
                -command [list symbology::lab::Select $id]
            ztk::class $w add segmented
            ztk::class $w add labfeature
            foreach {key dir} {Left -1 Right 1 Up -1 Down 1} {
                bind $w <Key-$key> "symbology::lab::Roam $dir; break"
            }
            bind $w <Key-Delete> {symbology::lab::RemoveFeature; break}
        }
        set text [Short $f]
        if {[lsearch -exact -index 0 $faults $id] >= 0} {append text "  !"}
        $w configure -text $text \
            -takefocus [expr {$id eq [symbology::labmodel::get sel]}]
        ztk::tooltip $w "[dict get [concat {name {}} [symbology::labdata class [dict get $f class]]] name]"
        # The ground area stays last.
        flex $w -order [expr {$id eq "below" ? 99 : 1}]
    }
}

proc symbology::lab::Select {id} {
    if {$id eq [symbology::labmodel::get sel]} return
    symbology::labmodel::select $id
    Refresh 1
    Result
    ShowFaults
    DrawSoon
    EffectSoon
    if {[llength [info commands ::dbg::feature]]} {catch {dbg::feature $id}}
}

proc symbology::lab::Roam {dir} {
    variable D
    set ids [lmap f [symbology::labmodel::features] {dict get $f id}]
    set i [lsearch -exact $ids [symbology::labmodel::get sel]]
    set id [lindex $ids [expr {($i + $dir + [llength $ids]) % [llength $ids]}]]
    Select $id
    focus $D.stack.list.b_$id
}

proc symbology::lab::AddFeature {} {
    variable D
    set class [string toupper [lindex [Words [$D.stack.add get]] 0]]
    if {$class eq ""} return
    $D.stack.add set {}
    if {[symbology::labdata class $class] eq "" && [catch {engine::attributes $class}]} {
        Note "No S-57 class [string range $class 0 20]." alert
        return
    }
    symbology::labmodel::add $class
    Refresh 1
    Now
    FocusForm
}

proc symbology::lab::RemoveFeature {} {
    variable D
    if {![symbology::labmodel::remove [symbology::labmodel::get sel]]} return
    Refresh 1
    Now
    focus $D.stack.list.b_[symbology::labmodel::get sel]
}

proc symbology::lab::Buttons {} {
    variable D
    variable geometry
    foreach what {undo redo} {
        $D.bar.$what state [expr {[symbology::labmodel::can $what] ? "!disabled" : "disabled"}]
    }
    $D.bar.reset state [expr {[symbology::labmodel::modified] ? "!disabled" : "disabled"}]
    set f [symbology::labmodel::feature [symbology::labmodel::get sel]]
    set class [dict get $f class]
    $D.stack.remove state [expr {[symbology::labmodel::removable [dict get $f id]] ? "!disabled" : "disabled"}]
    set values {}
    foreach c [symbology::labdata related [symbology::labmodel::get class]] {
        lappend values "$c  [dict get [symbology::labdata class $c] name]"
    }
    $D.stack.add configure -values $values

    # The geometry: a control only when the class permits more than one.
    set g $D.stack.geo
    set info [symbology::labdata class $class]
    set prims [expr {$info eq "" || [dict get $f id] eq "below" ? "" : [split [dict get $info prims] {}]}]
    if {[llength $prims] < 2} {set prims {}}
    set have [lmap w [winfo children $g] {string range [winfo name $w] 2 end}]
    if {$have ne [string tolower $prims]} {
        foreach w [winfo children $g] {destroy $w}
        foreach p $prims {
            set w $g.g_[string tolower $p]
            ttk::radiobutton $w -style Toolbutton -text [dict get {P Point L Line A Area S Soundings} $p] \
                -variable symbology::lab::geometry -value $p -command symbology::lab::GeometryPicked
            pack $w -side left
        }
    }
    ztk::class $g [expr {[llength $prims] ? "remove" : "add"}] gone

    # The ground of the state, or the depths of an edit.
    set token [symbology::labmodel::token]
    if {$token eq ""} {
        $D.bar.ground set "Other depths"
    } elseif {[symbology::labmodel::get ground] eq "usual"} {
        $D.bar.ground set "Usual: [string tolower [symbology::ground name $token] 0 0]"
    } else {
        $D.bar.ground set [symbology::ground label $token]
    }
}

proc symbology::lab::GeometryPicked {} {
    variable geometry
    if {[symbology::labmodel::prim [symbology::labmodel::get sel] $geometry]} {
        Refresh
        Later
    }
}

# A pick of a ground puts back its depths, also when it is the ground of
# before and an edit changed the depths.
proc symbology::lab::GroundPicked {} {
    variable D
    set i [$D.bar.ground current]
    if {$i < 0} return
    set token [expr {$i == 0 ? "usual" : [dict get [lindex [symbology::ground list] $i-1] token]}]
    symbology::state::set ground $token
    SetGround $token
}

# The state has another ground. Undo also sets the state, after the model
# has the ground: the edited depths of that model stay.
proc symbology::lab::GroundChanged {key token} {
    if {![symbology::labmodel::ready] || $token eq [symbology::labmodel::get ground]} return
    SetGround $token
}

proc symbology::lab::SetGround {token} {
    if {[symbology::labmodel::ground $token]} {
        Refresh [expr {[symbology::labmodel::get sel] eq "below"}]
        Later
    } else {
        # The control shows the name of the pick: write its usual text.
        Buttons
    }
}

# ---- the form -----------------------------------------------------------------------

proc symbology::lab::Schema {class} {
    variable schema
    if {![dict exists $schema $class]} {
        if {[catch {engine::attributes $class} d]} {
            set d [dict create class $class name $class s101 {} attributes {}]
        }
        set byname {}
        foreach a [dict get $d attributes] {dict set byname [dict get $a acronym] $a}
        dict set schema $class [dict create info $d attributes $byname]
    }
    return [dict get $schema $class]
}

# The dict of one attribute of a class, or of an attribute that the class
# does not have.
proc symbology::lab::Info {class acronym} {
    variable byhand
    set s [Schema $class]
    if {[dict exists $s attributes $acronym]} {return [dict get $s attributes $acronym]}
    if {![dict exists $byhand $acronym]} {
        if {[catch {engine::attribute $acronym} d]} {
            set d [dict create acronym $acronym name $acronym type unknown unit {} values {} source none s101 {}]
        }
        dict set byhand $acronym $d
    }
    return [dict get $byhand $acronym]
}

# The name of a code: "red" for the code 3 of COLOUR.
proc symbology::lab::Meaning {class acronym code} {
    set values [dict get [Info $class $acronym] values]
    if {[dict exists $values $code]} {return [dict get $values $code]}
    return $code
}

# Makes the rows of the selected feature: the attributes with a value, the
# others of the class, and those that change no picture.
proc symbology::lab::Form {} {
    variable D
    variable shown
    variable inputs
    variable extra
    variable filling
    variable effects
    variable effectkey
    variable unset
    variable sorted
    set sorted 0
    set effects {}
    set effectkey {}
    set r $D.main.left.rows
    foreach w [winfo children $r] {destroy $w}
    flex scroll $r 0 0
    set f [symbology::labmodel::feature [symbology::labmodel::get sel]]
    set id [dict get $f id]
    set class [dict get $f class]
    set all [dict get [Schema $class] attributes]
    set set {}
    set other {}
    set dropped {}
    dict for {a v} [dict get $f attrs] {lappend set $a}
    if {[dict exists $extra $id]} {
        foreach a [dict get $extra $id] {if {$a ni $set} {lappend set $a}}
    }
    dict for {a info} $all {
        if {$a in $set} continue
        if {[dict get $info source] eq "dropped"} {lappend dropped $a} else {lappend other $a}
    }
    set shown {}
    set inputs {}
    set unset $other
    set n 0
    ttk::label $r.about -anchor w -justify left
    ztk::class $r.about add about
    Wrap $r.about 4
    foreach {title list} [list "Set" $set "Not set" $other "Not in S-101: no change of the picture" $dropped] {
        if {![llength $list]} continue
        ttk::label $r.h[incr n] -text "$title ([llength $list])" -anchor w
        ztk::class $r.h$n add group
        foreach a $list {
            Row $class $a
            lappend shown $a
        }
    }
    if {![dict size $all]} {
        ttk::label $r.none -justify left -wraplength 280 -anchor w -text \
            "This tile57 has no attribute list for $class. Add an attribute by its acronym."
        ztk::class $r.none add about
    }
    $D.main.left.find.text delete 0 end
    Fill
}

# One row: the acronym and the name, the input with its unit, a button that
# clears the value, and the line of a fault.
proc symbology::lab::Row {class a} {
    variable D
    variable inputs
    set info [Info $class $a]
    set w $D.main.left.rows.r_$a
    frame $w -borderwidth 0
    ztk::class $w add labrow
    frame $w.head -borderwidth 0
    ttk::label $w.head.acr -text $a -anchor w
    ztk::class $w.head.acr add acr
    ttk::label $w.head.name -text [dict get $info name] -anchor w
    ztk::class $w.head.name add attrname
    pack $w.head.acr $w.head.name -side top -fill x
    set type [dict get $info type]
    set values [dict get $info values]
    frame $w.in -borderwidth 0
    ztk::class $w.in add labin
    set items [list]
    dict for {c name} $values {lappend items "$c $name"}
    switch -- $type {
        enum {
            # Only a value of the list: a typed text has no meaning here.
            ttk::combobox $w.in.v -values $items -width 12 -placeholder "not set" -state readonly \
                -textvariable symbology::lab::V($a)
        }
        list {
            frame $w.in.chips -borderwidth 0
            ztk::class $w.in.chips add chips
            ztk::accessible $w.in.chips -name "$a, [dict get $info name]" -role list
            ttk::combobox $w.in.v -values $items -width 12 -placeholder "not set: add a value" -state readonly
            bind $w.in.v <<ComboboxSelected>> [list symbology::lab::ChipAdd $a]
            bind $w.in.v <Key-Return> "[list symbology::lab::ChipAdd $a]; break"
        }
        integer - float {
            lassign [symbology::labmodel::range $a] min max step
            ttk::spinbox $w.in.v -width 8 -placeholder "not set" -increment $step \
                -from [expr {$min eq "" ? -1000 : $min}] -to [expr {$max eq "" ? 10000000 : $max}] \
                -textvariable symbology::lab::V($a)
        }
        default {
            ttk::entry $w.in.v -width 12 -textvariable symbology::lab::V($a) \
                -placeholder [expr {[symbology::labmodel::date $a] ? "YYYYMMDD" : "not set"}]
        }
    }
    ttk::label $w.unit -text [dict get $info unit] -anchor w
    ztk::class $w.unit add unit
    ttk::button $w.clear -text "×" -width 2 -takefocus 0 \
        -command [list symbology::lab::Clear $a]
    ztk::class $w.clear add clear
    ztk::tooltip $w.clear "Clear $a (Ctrl+Del)"
    ztk::accessible $w.clear -name "Clear $a"
    ttk::label $w.fault -text "" -anchor w -justify left
    ztk::class $w.fault add fault
    ztk::class $w.fault add gone
    ztk::accessible $w.fault -role alert
    Wrap $w.fault
    frame $w.effect -borderwidth 0
    ztk::class $w.effect add effect
    ztk::class $w.effect add gone

    set unit [dict get $info unit]
    ztk::accessible $w.in.v -name "$a, [dict get $info name][expr {$unit eq {} ? {} : ", $unit"}]"
    ztk::class $w.in.v add labinput
    bindtags $w.in.v [linsert [bindtags $w.in.v] 0 LabInput]
    ztk::tooltip $w.head.acr [Help $info]
    ztk::tooltip $w.head.name [Help $info]
    dict set inputs $a $w.in.v
}

# What an attribute is, and where its value goes.
proc symbology::lab::Help {info} {
    set text "[dict get $info acronym]: [dict get $info name]"
    set paths [dict get $info s101]
    if {[llength $paths]} {
        append text "\nS-101: [join $paths {, }]"
    } elseif {[dict get $info source] eq "dropped"} {
        append text "\nS-101 has no attribute for it, so it changes no picture."
    }
    return $text
}

# The text of an input for a value: the code and its name.
# A typed character in a list field: 1 when the field used it. The
# characters of one second are one text, up to Enter.
set symbology::lab::jump {}
proc symbology::lab::Jump {w char state} {
    variable jump
    if {[winfo class $w] ne "TCombobox" || ($state & 12) || [string length $char] != 1
            || ![string is print $char]} {return 0}
    set now [clock milliseconds]
    if {[lindex $jump 0] ne $w || $now - [lindex $jump 1] > 1000} {
        set jump [list $w $now ""]
    }
    set text [string tolower [lindex $jump 2]$char]
    set jump [list $w $now $text]
    foreach v [$w cget -values] {
        set v [string tolower $v]
        if {[string first $text $v] == 0 || [string first $text [regsub {^\S+ } $v {}]] == 0} {
            $w current [lsearch -exact [string tolower [$w cget -values]] $v]
            break
        }
    }
    return 1
}

proc symbology::lab::Text {info value} {
    if {[dict get $info type] eq "enum" && [dict exists $info values $value]} {
        return "$value [dict get $info values $value]"
    }
    return $value
}

# Writes the values of the model in the inputs.
proc symbology::lab::Fill {} {
    variable V
    variable shown
    variable filling
    variable inputs
    set f [symbology::labmodel::feature [symbology::labmodel::get sel]]
    set class [dict get $f class]
    foreach a [dict keys [dict get $f attrs]] {
        # Undo brings back an attribute that has no row.
        if {$a ni $shown} {
            Row $class $a
            lappend shown $a
        }
    }
    set filling 1
    foreach a $shown {
        set info [Info $class $a]
        set value [expr {[dict exists $f attrs $a] ? [dict get $f attrs $a] : ""}]
        # A person who types a name keeps the typed text.
        if {![info exists V($a)] || ([Text $info $value] ne $V($a)
                && ([focus] ne [dict get $inputs $a] || [Value $info $V($a)] ne $value))} {
            set V($a) [Text $info $value]
        }
        if {[dict get $info type] eq "list"} {Chips $a}
        Mark $a
    }
    set filling 0
    About
}

proc symbology::lab::Value {info text} {
    if {[dict get $info type] eq "enum"} {
        # A value of the list can have the mark of the same drawing.
        regsub { \(same drawing\)$} $text {} text
        return [symbology::labmodel::code [dict get $info values] $text]
    }
    return [string trim $text]
}

# After a pick, the input has the name of the value with no mark.
proc symbology::lab::Tidy {a} {
    variable V
    variable filling
    variable shown
    if {$a ni $shown} return
    set class [dict get [symbology::labmodel::feature [symbology::labmodel::get sel]] class]
    set info [Info $class $a]
    set filling 1
    set V($a) [Text $info [Value $info $V($a)]]
    set filling 0
}

proc symbology::lab::About {} {
    variable D
    variable good
    set f [symbology::labmodel::feature [symbology::labmodel::get sel]]
    set class [dict get $f class]
    set info [dict get [Schema $class] info]
    set text "[dict get [concat [list name $class] [symbology::labdata class $class]] name]: [llength [dict get $info attributes]] attributes, [dict size [dict get $f attrs]] set."
    set r [Of $good [dict get $f id]]
    if {$r ne "" && [dict get $r s101 class] ne ""} {
        append text " S-101 class: [dict get $r s101 class]."
    } elseif {$class eq "TOPMAR"} {
        append text " S-101 has the topmark as an attribute of the buoy or beacon."
    }
    if {[winfo exists $D.main.left.rows.about]} {$D.main.left.rows.about configure -text $text}
}

# The marks of a row: a value that is not the one of the start, and an
# attribute with a value.
proc symbology::lab::Mark {a} {
    variable D
    set w $D.main.left.rows.r_$a
    set id [symbology::labmodel::get sel]
    set changed [symbology::labmodel::changed $id $a]
    ztk::class $w.head.acr [expr {$changed ? "add" : "remove"}] changed
    $w.head.acr configure -text [expr {$changed ? "$a •" : $a}]
    set value [symbology::labmodel::value $id $a]
    $w.clear state [expr {$value eq "" ? "disabled" : "!disabled"}]
    ztk::class $w.clear [expr {$value eq "" ? "add" : "remove"}] unused
}

proc symbology::lab::Edited {name a op} {
    variable V
    variable filling
    if {$filling} return
    if {[string match {*(same drawing)} $V($a)]} {after idle [list symbology::lab::Tidy $a]}
    set id [symbology::labmodel::get sel]
    set info [Info [dict get [symbology::labmodel::feature $id] class] $a]
    Change $a [Value $info $V($a)]
}

proc symbology::lab::Change {a value} {
    if {![symbology::labmodel::set [symbology::labmodel::get sel] $a $value]} return
    Mark $a
    Buttons
    Later
}

proc symbology::lab::Clear {a} {
    variable V
    variable inputs
    set V($a) {}
    symbology::labmodel::settle
    Fill
    focus [dict get $inputs $a]
}

proc symbology::lab::ClearFocus {w} {
    variable inputs
    dict for {a input} $inputs {
        if {$input eq $w} {
            Clear $a
            return
        }
    }
}

# Enter in an input, and a move out of it: the edit is complete.
proc symbology::lab::Leave {} {
    variable timer
    symbology::labmodel::settle
    if {$timer ne ""} Now
    ShowFaults
}

proc symbology::lab::Wheel {delta} {
    variable D
    lassign [flex scroll $D.main.left.rows] x y
    flex scroll $D.main.left.rows $x [expr {$y - $delta * 48 / 120}]
}

# The next stop of Tab in the form after W, or the one before. 0: Tab
# leaves the form.
proc symbology::lab::Tab {w dir} {
    variable D
    variable shown
    variable inputs
    set stops {}
    foreach a $shown {
        set row $D.main.left.rows.r_$a
        if {"gone" in [ztk::class $row]} continue
        # The chips are one stop: the one of the last visit.
        if {[winfo exists $row.in.chips]} {
            foreach chip [winfo children $row.in.chips] {
                if {$chip eq $w || (![string match $row.in.chips.* $w] && [$chip cget -takefocus])} {lappend stops $chip}
            }
        }
        lappend stops [dict get $inputs $a]
        if {[winfo exists $row.effect.go]} {lappend stops $row.effect.go}
    }
    set to [lindex $stops [expr {[lsearch -exact $stops $w] + $dir}]]
    if {$to eq ""} {return 0}
    focus $to
    return 1
}

proc symbology::lab::FocusForm {} {
    variable shown
    variable inputs
    if {![llength $shown]} return
    focus [dict get $inputs [lindex $shown 0]]
}

proc symbology::lab::Find {} {
    variable D
    variable shown
    variable inputs
    set text [string tolower [string trim [$D.main.left.find.text get]]]
    set class [dict get [symbology::labmodel::feature [symbology::labmodel::get sel]] class]
    foreach a $shown {
        set hit [expr {$text eq "" || [Match $text "$a [dict get [Info $class $a] name]"]}]
        ztk::class $D.main.left.rows.r_$a [expr {$hit ? "remove" : "add"}] gone
    }
    foreach w [winfo children $D.main.left.rows] {
        if {[string match h* [winfo name $w]]} {
            ztk::class $w [expr {$text eq "" ? "remove" : "add"}] gone
        }
    }
}

proc symbology::lab::AddAttribute {} {
    variable D
    variable extra
    variable shown
    variable inputs
    set a [string toupper [string trim [$D.main.left.find.hand get]]]
    if {$a eq ""} return
    set id [symbology::labmodel::get sel]
    if {$a ni $shown} {
        if {[catch {engine::attribute $a}]} {
            Note "S-57 has no attribute [string range $a 0 20]." alert
            return
        }
        dict lappend extra $id $a
        Form
    }
    $D.main.left.find.hand delete 0 end
    set w [dict get $inputs $a]
    update idletasks
    focus $w
}

# ---- an ordered list, such as COLOUR ------------------------------------------------

proc symbology::lab::Codes {a} {
    set v [symbology::labmodel::value [symbology::labmodel::get sel] $a]
    if {$v eq ""} {return {}}
    return [split $v ,]
}

# The chips of a list, one for each value, in order.
proc symbology::lab::Chips {a {go {}}} {
    variable D
    variable inputs
    set class [dict get [symbology::labmodel::feature [symbology::labmodel::get sel]] class]
    set c $D.main.left.rows.r_$a.in.chips
    set codes [Codes $a]
    # A focus in the chips stays in them.
    if {$go eq "" && [string match $c.* [focus]]} {set go [string range [winfo name [focus]] 1 end]}
    foreach w [winfo children $c] {destroy $w}
    set i 0
    foreach code $codes {
        set w $c.c$i
        set name [Meaning $class $a $code]
        ttk::button $w -text [expr {$name eq $code ? $code : "$code $name"}] \
            -takefocus [expr {$i == 0}] -command [list focus $w]
        if {$a eq "COLOUR" && [set img [Swatch $code]] ne ""} {
            $w configure -image $img -compound left
        }
        ztk::class $w add chip
        bind $w <Key-Tab> {if {[symbology::lab::Tab %W 1]} break}
        bind $w <Shift-Key-Tab> {if {[symbology::lab::Tab %W -1]} break}
        ztk::tooltip $w "Del removes it. Shift+Left and Shift+Right move it."
        ztk::accessible $w -name "$a [expr {$i + 1}] of [llength $codes]: $name" \
            -description "Delete removes it. Shift and Left or Right move it."
        foreach {key script} [list \
                Delete [list ChipRemove $a $i] BackSpace [list ChipRemove $a $i] \
                Left [list ChipGo $a [expr {$i - 1}]] Right [list ChipGo $a [expr {$i + 1}]] \
                Shift-Left [list ChipMove $a $i -1] Shift-Right [list ChipMove $a $i 1] \
                Alt-Left [list ChipMove $a $i -1] Alt-Right [list ChipMove $a $i 1]] {
            regsub {^(Shift-|Alt-)?} $key {&Key-} seq
            bind $w <$seq> "symbology::lab::$script; break"
        }
        incr i
    }
    ztk::class $c [expr {[llength $codes] ? "remove" : "add"}] gone
    [dict get $inputs $a] configure -placeholder [expr {[llength $codes] ? "add a value" : "not set: add a value"}]
    if {$go ne ""} {ChipGo $a $go}
}

proc symbology::lab::ChipGo {a i} {
    variable D
    variable inputs
    set n [llength [Codes $a]]
    if {$i >= $n} {set i [expr {$n - 1}]}
    if {$i < 0} {
        if {$n == 0} {focus [dict get $inputs $a]}
        return
    }
    foreach w [winfo children $D.main.left.rows.r_$a.in.chips] {$w configure -takefocus 0}
    $D.main.left.rows.r_$a.in.chips.c$i configure -takefocus 1
    focus $D.main.left.rows.r_$a.in.chips.c$i
}

proc symbology::lab::ChipSet {a codes go} {
    symbology::labmodel::settle
    Change $a [join $codes ,]
    Chips $a $go
}

proc symbology::lab::ChipAdd {a} {
    variable jump {}
    variable inputs
    set w [dict get $inputs $a]
    set info [Info [dict get [symbology::labmodel::feature [symbology::labmodel::get sel]] class] $a]
    set codes [Codes $a]
    foreach part [split [$w get] ,] {
        set code [symbology::labmodel::code [dict get $info values] $part]
        if {$code ne ""} {lappend codes $code}
    }
    $w set {}
    if {[llength $codes] == [llength [Codes $a]]} return
    symbology::labmodel::settle
    Change $a [join $codes ,]
    Chips $a
}

proc symbology::lab::ChipRemove {a i} {
    ChipSet $a [lreplace [Codes $a] $i $i] $i
}

proc symbology::lab::ChipMove {a i dir} {
    set codes [Codes $a]
    set j [expr {$i + $dir}]
    if {$j < 0 || $j >= [llength $codes]} return
    set v [lindex $codes $i]
    ChipSet $a [linsert [lreplace $codes $i $i] $j $v] $j
}

# A small square with the colour of a code of COLOUR.
proc symbology::lab::Swatch {code} {
    variable paints
    if {![dict exists $paints $code]} {return {}}
    set img symbology::lab::swatch$code
    if {$img ni [image names]} {
        image create photo $img -width 12 -height 12
        $img put #808080 -to 0 0 12 12
        $img put [dict get $paints $code] -to 1 1 11 11
    }
    return $img
}

# ---- the run ------------------------------------------------------------------------

proc symbology::lab::Later {args} {
    variable timer
    variable delay
    if {![symbology::labmodel::ready]} return
    after cancel $timer
    EffectStop
    set timer [after $delay symbology::lab::Run]
}

proc symbology::lab::Now {} {
    variable timer
    after cancel $timer
    Run
    ShowFaults
}

proc symbology::lab::busy {} {
    variable timer
    variable drawtimer
    expr {$timer ne "" || $drawtimer ne ""}
}

proc symbology::lab::result {} {
    variable good
    return $good
}

# Each bad value of each feature.
proc symbology::lab::Check {} {
    set out {}
    foreach f [symbology::labmodel::features] {
        dict for {a v} [dict get $f attrs] {
            set text [symbology::labmodel::check [Info [dict get $f class] $a] $v]
            if {$text ne ""} {lappend out [list [dict get $f id] $a $text]}
        }
    }
    return $out
}

# Runs the rules for the model. A bad value stops here: the last good
# result and its picture stay.
proc symbology::lab::Run {} {
    variable timer
    variable faults
    variable faulttimer
    variable faultdelay
    variable good
    variable ran
    variable base
    variable step
    set timer {}
    if {![symbology::labmodel::ready]} return
    set faults [Check]
    after cancel $faulttimer
    if {[llength $faults]} {
        # The person can still be in the middle of the value.
        set faulttimer [after $faultdelay symbology::lab::ShowFaults]
        return
    }
    set spec [symbology::labmodel::spec]
    set mariner [symbology::state::get mariner]
    if {[list $spec $mariner] ne $ran} {
        if {[catch {Timed "portray feature" engine::labPortray $spec $mariner} result]} {
            set faults [list [Blame $result]]
            ShowFaults
            return
        }
        # The marks compare with the result before the edit. The keys of one
        # value are one edit.
        set key $symbology::labmodel::open
        if {$key eq "" || $key ne $step} {set base $good}
        set step $key
        set good $result
        set ran [list $spec $mariner]
        Result
        if {[llength [info commands ::dbg::show]]} {
            dbg::show $result -rerun [list engine::dbgPortray $spec]
            catch {dbg::feature [symbology::labmodel::get sel]}
        }
        event generate . <<LabResult>> -when tail
    }
    ShowFaults
    Draw
    EffectSoon
}

# The feature and the attribute that an error of the engine names.
proc symbology::lab::Blame {text} {
    set id {}
    set acronym {}
    if {[regexp {^feature ([^:]+): *(.*)$} $text -> name rest]
            && [symbology::labmodel::feature $name] ne ""} {
        set id $name
        set text $rest
        foreach a [dict keys [dict get [symbology::labmodel::feature $id] attrs]] {
            if {[regexp "\\m$a\\M" $text]} {
                set acronym $a
                break
            }
        }
    }
    return [list $id $acronym "[string toupper [string index $text 0]][string range $text 1 end]"]
}

# The faults beside their fields, and one line below the picture.
proc symbology::lab::ShowFaults {} {
    variable D
    variable built
    variable faults
    variable faulttimer
    variable shown
    variable inputs
    if {!$built} return
    after cancel $faulttimer
    set faulttimer {}
    set sel [symbology::labmodel::get sel]
    set here {}
    foreach f $faults {
        lassign $f id a text
        if {$id eq $sel} {dict set here $a $text}
    }
    foreach a $shown {
        set w $D.main.left.rows.r_$a
        set text [expr {[dict exists $here $a] ? [dict get $here $a] : ""}]
        if {[$w.fault cget -text] ne $text} {
            $w.fault configure -text $text
            Describe $a
        }
        ztk::class $w.fault [expr {$text eq "" ? "add" : "remove"}] gone
        [dict get $inputs $a] state [expr {$text eq "" ? "!invalid" : "invalid"}]
    }
    Stack
    if {[llength $faults]} {
        lassign [lindex $faults 0] id a text
        set where {}
        if {$id ne "" && $id ne $sel} {set where "[dict get [symbology::labmodel::feature $id] class]: "}
        Note "$where$text The picture shows the last good values." alert
    } else {
        Note [Summary]
    }
    ztk::class $D.main.right.well [expr {[llength $faults] ? "add" : "remove"}] stale
}

proc symbology::lab::Note {text {kind {}}} {
    variable D
    $D.main.right.note configure -text $text
    ztk::class $D.main.right.note [expr {$kind eq "alert" ? "add" : "remove"}] alert
    ztk::accessible $D.main.right.note -role [expr {$kind eq "alert" ? "alert" : "status"}]
}

# What the rules drew, in one line.
proc symbology::lab::Summary {} {
    variable good
    if {$good eq ""} return
    set ids {}
    foreach f [dict get $good features] {
        if {[dict get $f id] eq "below"} continue
        foreach e [dict get $f trace] {
            if {[dict get $e event] eq "err"} {
                return "[dict get $f class]: the rule failed. [dict get $e message]"
            }
        }
        foreach item [dict get $f items] {
            if {[dict get $item kind] eq "text"} {
                lappend ids "\"[dict get $item id]\""
            } elseif {[dict get $item id] ni {{} simple} && [dict get $item id] ni $ids} {
                lappend ids [dict get $item id]
            }
        }
    }
    if {[symbology::labmodel::get class] eq "SOUNDG"} {
        return "tile57 draws the soundings with no instruction of the rules."
    }
    if {![llength $ids]} {return "The rules draw no symbol, line style, pattern, or text."}
    return "Draws [join $ids {, }]."
}

# ---- the result ------------------------------------------------------------------------

# The entry of one feature in a result, or "".
proc symbology::lab::Of {result id} {
    if {$result eq ""} {return {}}
    foreach f [dict get $result features] {
        if {[dict get $f id] eq $id} {return $f}
    }
    return {}
}

proc symbology::lab::Result {} {
    variable D
    variable good
    variable base
    if {$good eq ""} return
    set t $D.main.right.out.instructions.tree
    $t delete [$t children {}]
    set sel [symbology::labmodel::get sel]
    set first {}
    foreach f [dict get $good features] {
        set id [dict get $f id]
        set now [dict get $f instructions]
        set old [Of $base $id]
        set rows [expr {$old eq "" ? [lmap r $now {list same {*}$r {}}] :
            [symbology::labmodel::diff [dict get $old instructions] $now]}]
        set changed 0
        foreach r $rows {if {[lindex $r 0] ne "same"} {incr changed}}
        if {![llength $rows] && $id ne $sel} continue
        set s101 [dict get $f s101 class]
        $t insert {} end -id $id -tags head -text [dict get $f class] \
            -open [expr {$id eq $sel || $changed > 0}] \
            -values [list [expr {$s101 eq "" ? "" : $s101}] [expr {$changed ? "$changed changed" : ""}]]
        # The selected feature is the first one.
        if {$id eq $sel} {$t move $id {} 0}
        if {![llength $rows]} {
            $t insert $id end -text "No instruction" -values [list [expr {
                [dict get $f class] eq "TOPMAR" ? "the buoy or beacon draws it" : ""}] {}]
        }
        foreach r $rows {
            lassign $r mark key value was
            set tags {}
            if {$mark ne "same"} {lappend tags mark}
            if {$mark eq "removed"} {set tags removed}
            set row [$t insert $id end -text $key -tags $tags -values [list $value [expr {
                $mark eq "same" ? "" : $mark eq "changed" ? "was $was" : $mark}]]]
            if {$mark ne "same" && $first eq ""} {set first $row}
        }
    }
    # The first change is in view.
    if {$first ne ""} {$t see $first}

    set t $D.main.right.out.s101.tree
    $t delete [$t children {}]
    set f [Of $good $sel]
    set old [Of $base $sel]
    if {$f ne "" && [dict get $f s101 class] ne ""} {
        $t insert {} end -id top -tags head -text [dict get $f s101 class] -open 1 -values {{} {}}
        set was {}
        if {$old ne ""} {set was [Flat [dict get $old s101 attrs]]}
        S101 $t top [dict get $f s101 attrs] {} $was [expr {$old ne ""}]
        # The values that are gone.
        set now [Flat [dict get $f s101 attrs]]
        dict for {path v} $was {
            if {![dict exists $now $path]} {
                $t insert top end -text $path -tags removed -values [list $v removed]
            }
        }
    } else {
        $t configure -emptytext [expr {$f ne "" && [dict get $f class] eq "TOPMAR" ?
            "S-101 has the topmark as an attribute of the buoy or beacon." : "S-101 has no class for this feature."}]
    }
    About
    Reads $f
    First
}

# The attributes of a tree as a dict: "rhythmOfLight.signalPeriod" -> value.
proc symbology::lab::Flat {tree {path {}}} {
    set out {}
    foreach a $tree {
        set p $path[dict get $a code]
        if {[dict get $a complex]} {
            set n 0
            foreach i [dict get $a instances] {
                incr n
                set out [dict merge $out [Flat $i "$p[expr {$n > 1 ? "\[$n\]" : ""}]."]]
            }
        } else {
            dict set out $p [join [dict get $a values] {, }]
        }
    }
    return $out
}

proc symbology::lab::S101 {t parent tree path was compare} {
    foreach a $tree {
        set p $path[dict get $a code]
        if {[dict get $a complex]} {
            set n 0
            foreach i [dict get $a instances] {
                incr n
                set row [$t insert $parent end -text [dict get $a code] -open 1 -values {{} {}}]
                S101 $t $row $i "$p[expr {$n > 1 ? "\[$n\]" : ""}]." $was $compare
            }
        } else {
            set v [join [dict get $a values] {, }]
            set mark {}
            if {$compare && ![dict exists $was $p]} {
                set mark new
            } elseif {$compare && [dict get $was $p] ne $v} {
                set mark "was [dict get $was $p]"
            }
            $t insert $parent end -text [dict get $a code] -tags [expr {$mark eq "" ? {} : "mark"}] \
                -values [list $v $mark]
        }
    }
}

# The rows of the attributes that the rules read get a mark: a change of
# their value can change the picture.
proc symbology::lab::Reads {f} {
    variable D
    variable good
    variable shown
    if {$f eq ""} return
    set events [dict get $f trace]
    # The topmark is an attribute of its buoy, so its rule is there.
    if {![llength $events]} {
        foreach g [dict get $good features] {lappend events {*}[dict get $g trace]}
    }
    set read {}
    foreach e $events {
        if {[dict get $e event] ne "attr"} continue
        dict set read [symbology::labeffect::path $e] 1
    }
    set class [dict get $f class]
    foreach a $shown {
        set info [Info $class $a]
        set hit 0
        foreach p [dict get $info s101] {
            if {[dict exists $read $p]} {set hit 1; break}
        }
        set w $D.main.left.rows.r_$a.head.name
        ztk::class $w [expr {$hit ? "add" : "remove"}] read
        ztk::tooltip $w "[Help $info]\n[expr {$hit ? "The rules read it." : "The rules did not read it."}]"
    }
}

# ---- what each attribute does ---------------------------------------------------------

# Another kind of symbols makes "Only with simplified symbols" false at
# once. Its line is blank until the next answer, and the rows do not move.
proc symbology::lab::MarinerChanged {args} {
    variable effects
    variable built
    if {!$built || ![symbology::labmodel::ready]} return
    set class [dict get [symbology::labmodel::feature [symbology::labmodel::get sel]] class]
    dict for {a e} $effects {
        if {[dict get $e kind] eq "symbols"} {
            dict set effects $a {kind wait}
            Effect $class $a
        }
    }
    Later
}

# Ends the work. The rows keep what they say until the next answer.
proc symbology::lab::EffectStop {} {
    variable effecttimer
    after cancel $effecttimer
    set effecttimer {}
    symbology::labeffect::cancel
}

# 1 while the work goes on.
proc symbology::lab::judging {} {
    variable effecttimer
    expr {$effecttimer ne ""}
}

proc symbology::lab::EffectSoon {} {
    variable effecttimer
    variable effectdelay
    EffectStop
    set effecttimer [after $effectdelay symbology::lab::EffectStart]
}

# The settings with one value: a value at its default is not in them.
proc symbology::lab::With {mariner key value} {
    dict set mariner $key $value
    if {[dict get [engine::dbgMariner] $key] eq $value} {dict unset mariner $key}
    return $mariner
}

proc symbology::lab::Simplified {} {
    expr {bool([dict get [dict merge [engine::dbgMariner] [symbology::state::get mariner]] simplified_points])}
}

proc symbology::lab::EffectStart {} {
    variable effecttimer
    variable effectkey
    variable faults
    variable shown
    variable ran
    set effecttimer {}
    if {[symbology::state::get tab] ne "lab" || [llength $faults] || $ran eq ""} return
    set id [symbology::labmodel::get sel]
    set class [dict get [symbology::labmodel::feature $id] class]
    # tile57 draws a sounding with no rule, so the instructions do not say
    # what its attributes do.
    if {$class eq "SOUNDG"} return
    set key [list $id $ran [lsort $shown]]
    if {$key eq $effectkey} return
    set mariner [symbology::state::get mariner]
    set all [dict merge [engine::dbgMariner] $mariner]
    set more {}
    foreach k {radar_overlay show_full_sector_lines show_isolated_dangers_shallow four_shade_water} {
        lappend more [With $mariner $k [expr {![dict get $all $k]}]]
    }
    lappend more [With $mariner boundary_style [expr {[dict get $all boundary_style] eq "plain" ? "symbolized" : "plain"}]]
    set infos {}
    foreach a $shown {dict set infos $a [Info $class $a]}
    symbology::labeffect::start [dict create \
        model [symbology::labmodel::snapshot] id $id infos $infos \
        all [expr {[llength [dict get [Schema $class] info s101]] > 1}] mariner $mariner \
        other [With $mariner simplified_points [expr {![Simplified]}]] more $more \
        portray {engine::dbgQuiet engine::labPortray}]
    EffectStep $key
}

# A few calls of the rules, and then the events of the person.
proc symbology::lab::EffectStep {key} {
    variable effecttimer
    variable effectkey
    variable effects
    set end [expr {[clock milliseconds] + 16}]
    set more 1
    while {$more && [clock milliseconds] < $end} {set more [symbology::labeffect::step $end]}
    if {$more} {
        set effecttimer [after 4 [list symbology::lab::EffectStep $key]]
        return
    }
    set effecttimer {}
    set effectkey $key
    set effects [symbology::labeffect::result]
    Effects
}

# The first order of the rows below "Not set": the attributes that the rules
# read now, those that they read with the other kind of symbols, and the
# rest. An attribute with no read now gets a blank line for the answer. This is one more call
# of the rules, before the form is on the screen.
proc symbology::lab::First {} {
    variable good
    variable ran
    variable shown
    variable effects
    variable sorted
    if {$sorted || $good eq "" || $ran eq ""} return
    set sorted 1
    set id [symbology::labmodel::get sel]
    set class [dict get [symbology::labmodel::feature $id] class]
    if {$class eq "SOUNDG"} return
    lassign $ran spec mariner
    set mariner [With $mariner simplified_points [expr {![Simplified]}]]
    set now [symbology::labeffect::Paths $good $id]
    set other {}
    if {![catch {engine::dbgQuiet engine::labPortray $spec $mariner} result]} {
        set other [symbology::labeffect::Paths $result $id]
    }
    foreach a $shown {
        set info [Info $class $a]
        # A read of the value itself: the answer is a change, most times.
        if {[symbology::labeffect::Read $info $now]} continue
        dict set effects $a [dict create kind wait rank [expr {
            [symbology::labeffect::Read $info $now 1] ? 0 : [symbology::labeffect::Read $info $other 1] ? 1 : 2}]]
        Effect $class $a
    }
    Sort
}

# Writes the answer in the rows. The row with the focus, or the first one in
# the view, stays at its place on the screen.
proc symbology::lab::Effects {} {
    variable D
    variable shown
    set r $D.main.left.rows
    set class [dict get [symbology::labmodel::feature [symbology::labmodel::get sel]] class]
    set at [Anchor]
    if {$at ne ""} {set y0 [winfo rooty $at]}
    set moved 0
    foreach a $shown {if {[Effect $class $a]} {set moved 1}}
    if {!$moved || $at eq ""} return
    lassign [flex scroll $r] x y
    if {$y == 0 && ![string match $r.* [focus]]} return
    update idletasks
    flex scroll $r $x [expr {$y + [winfo rooty $at] - $y0}]
}

proc symbology::lab::Anchor {} {
    variable D
    variable shown
    set r $D.main.left.rows
    foreach a $shown {
        if {[string match $r.r_$a.* [focus]]} {return $r.r_$a}
    }
    set top [winfo rooty $r]
    foreach a $shown {
        if {[winfo ismapped $r.r_$a] && [winfo rooty $r.r_$a] >= $top} {return $r.r_$a}
    }
    return {}
}

proc symbology::lab::Sort {} {
    variable D
    variable shown
    variable unset
    set order {}
    foreach rank {0 1 2} {
        foreach a $unset {
            if {[symbology::labeffect::rank [EffectOf $a]] == $rank} {lappend order $a}
        }
    }
    set first [lsearch -exact $shown [lindex $unset 0]]
    if {$order eq $unset || $first < 0} return
    set shown [lreplace $shown $first [expr {$first + [llength $order] - 1}] {*}$order]
    # The rows after "Not set" stay after them.
    set after 0
    foreach w [winfo children $D.main.left.rows] {
        set a [string range [winfo name $w] 2 end]
        if {[string match r_* [winfo name $w]] && $a in $unset} {
            flex $w -order [expr {1 + [lsearch -exact $order $a]}]
            set after 1
        } elseif {$after} {
            flex $w -order 1000
        }
    }
}

proc symbology::lab::EffectOf {a} {
    variable effects
    if {[dict exists $effects $a]} {return [dict get $effects $a]}
    return {}
}

# The line of a row, or "".
proc symbology::lab::EffectText {class a} {
    set effect [EffectOf $a]
    if {$effect eq ""} return
    set with {}
    if {[dict exists $effect by]} {
        set by [dict get $effect by]
        set value [dict get $effect value]
        if {$value eq ""} {
            set with "no $by"
        } else {
            set another [expr {[symbology::labmodel::value [symbology::labmodel::get sel] $by] eq "" ? "" : "another "}]
            set with "$another$by, such as [Text [Info $class $by] $value]"
        }
    }
    switch -- [dict get $effect kind] {
        symbols {
            set text "Only with [expr {[Simplified] ? "paper chart" : "simplified"}] symbols"
            if {$with ne ""} {append text " and $with"}
            return $text
        }
        with {return "Only with $with"}
        wait {return " "}
        read {
            # A sector needs its two limits, and the job changes one value
            # of another attribute at a time.
            set pair [string map {SECTR1 SECTR2 SECTR2 SECTR1} [expr {$a in {SECTR1 SECTR2} ? $a : ""}]]
            if {$pair ne "" && [symbology::labmodel::value [symbology::labmodel::get sel] $pair] eq ""} {
                return "Only with $pair"
            }
            return "No visible effect found"
        }
        none {
            if {![dict exists [Schema $class] attributes $a]} {return "Not in the drawing"}
            return "In the spec, not in the drawing"
        }
    }
    return
}

# Writes the line of a row: 1 when the line came or went.
proc symbology::lab::Effect {class a} {
    variable D
    variable inputs
    set w $D.main.left.rows.r_$a
    set info [Info $class $a]
    set effect [EffectOf $a]
    set text [EffectText $class $a]
    # The title of the last group says it for its rows.
    if {[dict get $info source] eq "dropped" && [symbology::labmodel::value [symbology::labmodel::get sel] $a] eq ""} {
        set text {}
    }
    set f $w.effect
    # A line stays when its text goes, so that no row moves.
    if {$text eq "" && "gone" ni [ztk::class $f]} {set text " "}
    if {$text ne "" && ![winfo exists $f.text]} {
        ttk::label $f.text -anchor w -justify left
        pack $f.text -side left
    }
    if {[winfo exists $f.text]} {$f.text configure -text $text}
    set switch [expr {$effect ne "" && [dict get $effect kind] eq "symbols"}]
    if {$switch && ![winfo exists $f.go]} {
        ttk::button $f.go -text "Switch" -command [list symbology::lab::Switch $a]
        ztk::class $f.go add effectgo
        bindtags $f.go [linsert [bindtags $f.go] 0 LabInput]
        bind $f.go <Key-Return> {%W invoke; break}
        pack $f.go -side left
    } elseif {!$switch && [winfo exists $f.go]} {
        if {[focus] eq "$f.go"} {focus [dict get $inputs $a]}
        destroy $f.go
    }
    if {$switch} {
        set to "Switch to [expr {[Simplified] ? "paper chart" : "simplified"}] symbols"
        ztk::accessible $f.go -name $to -description "$a changes the drawing only with them."
        ztk::tooltip $f.go $to
    }
    set was [expr {"gone" in [ztk::class $f]}]
    ztk::class $f [expr {$text eq "" ? "add" : "remove"}] gone
    Describe $a

    # The values of the list that draw the same as the value now.
    if {[dict get $info type] eq "enum" && ![$w.in.v instate pressed]} {
        set same {}
        if {$effect ne "" && [dict exists $effect same]} {set same [dict get $effect same]}
        set items {}
        dict for {c name} [dict get $info values] {
            lappend items "$c $name[expr {$c in $same ? " (same drawing)" : ""}]"
        }
        if {[$w.in.v cget -values] ne $items} {$w.in.v configure -values $items}
    }
    expr {$was != ($text eq "")}
}

# The description of an input: its fault, or what its attribute does.
proc symbology::lab::Describe {a} {
    variable D
    variable inputs
    set w $D.main.left.rows.r_$a
    set text [$w.fault cget -text]
    if {$text eq "" && [winfo exists $w.effect.text]} {set text [string trim [$w.effect.text cget -text]]}
    ztk::accessible [dict get $inputs $a] -description $text
}

# Switches between the paper chart symbols and the simplified symbols. The
# row then has no button, so the focus goes to its input.
proc symbology::lab::Switch {a} {
    variable inputs
    symbology::state::set mariner [With [symbology::state::get mariner] simplified_points [expr {![Simplified]}]]
    focus [dict get $inputs $a]
    Now
}

# ---- the picture --------------------------------------------------------------------------

proc symbology::lab::DrawSoon {args} {
    variable drawtimer
    variable built
    if {!$built} return
    after cancel $drawtimer
    set drawtimer [after 60 symbology::lab::Draw]
}

# The device pixels in one logical pixel, 1 to 4: a photo has a whole
# density.
proc symbology::lab::Ratio {} {
    return [symbology::params screen]
}

proc symbology::lab::Draw {} {
    variable D
    variable drawtimer
    variable ran
    variable drawn
    variable zoom
    variable zooms
    variable size
    after cancel $drawtimer
    set drawtimer {}
    if {$ran eq "" || [symbology::state::get tab] ne "lab"} return
    set w [winfo width $D.main.right.well]
    set h [winfo height $D.main.right.well]
    if {$w < 20 || $h < 20} return
    # A bad zoom or size keeps the last picture.
    if {![string is double -strict $zoom] || $zoom < [lindex $zooms 0] || $zoom > [lindex $zooms 1]
            || $size ni {1 2 3 4}} {
        return
    }
    lassign $ran spec mariner
    # The engine draws at most 4 px for one px of its picture.
    set ratio [Ratio]
    set times [expr {min(4 / $ratio, $size)}]
    set palette [symbology::state::get palette]
    # The selected feature gets the text of the picture. The marks and the
    # instructions keep the order of the model.
    if {$spec eq [symbology::labmodel::spec]} {
        set spec [symbology::labmodel::spec [symbology::labmodel::get sel]]
    }
    set key [list $spec $mariner $w $h $zoom $times $ratio $palette]
    if {$key eq $drawn} return
    if {[catch {
        Timed "portray png" engine::labPng $spec \
            -size [list [expr {($w - 2) / $times}] [expr {($h - 2) / $times}]] \
            -at [symbology::labmodel::place] -zoom $zoom -palette $palette -ratio [expr {$times * $ratio}] -mariner $mariner
    } png]} {
        Note "No picture: $png" alert
        return
    }
    symbology::lab::photo configure -data $png -density $ratio
    set drawn $key
}

# ---- undo, redo, and reset --------------------------------------------------------------------

# Escape in the detail: the focus goes back to the list. 0 when the key is
# not for the editor.
proc symbology::lab::Escape {} {
    variable B
    variable D
    if {[symbology::state::get tab] ne "lab" || ![string match $D.* [focus]]
            || ![winfo viewable $B.list]} {return 0}
    focus $B.list
    return 1
}

proc symbology::lab::Undo {what} {
    variable D
    if {[symbology::state::get tab] ne "lab" || ![symbology::labmodel::ready]} return
    if {![symbology::labmodel::$what]} {
        symbology::state::set status [dict get {undo "No edit to undo." redo "No edit to redo."} $what]
        return
    }
    Restored
}

proc symbology::lab::Reset {} {
    if {[symbology::labmodel::reset]} Restored
}

proc symbology::lab::Restored {} {
    variable D
    set form [expr {[symbology::labmodel::get sel] ne $symbology::lab::current}]
    if {!$form && [symbology::labmodel::get sel] eq "below"} {set form 1}
    Refresh $form
    symbology::state::set ground [symbology::labmodel::get ground]
    Now
    if {[focus] eq "" || ![winfo viewable [focus]]} {focus $D.stack.list.b_[symbology::labmodel::get sel]}
}

# ---- the link from the catalogue ----------------------------------------------------------------

# The item of a catalogue tab, as {KIND ID} of the display items.
proc symbology::lab::Item {} {
    set tab [symbology::state::get tab]
    set id [symbology::state::get item]
    set kinds {symbols symbol lines line patterns pattern}
    if {$id eq "" || ![dict exists $kinds $tab]} {return {}}
    return [list [dict get $kinds $tab] $id]
}

# Shows the button "Open in the Lab" when a preset draws the item. The
# presets are read one at a time, at idle.
proc symbology::lab::Offer {} {
    variable index
    variable todo
    set item [Item]
    set b .body.detail.head.lab
    if {$item ne "" && [presetof {*}$item] ne ""} {
        if {[winfo manager $b] eq ""} {
            pack $b -side right -anchor n -padx {8 0} -before [lindex [pack slaves .body.detail.head] 0]
        }
        return
    }
    pack forget $b
    if {$item eq ""} return
    if {$index eq "" && ![llength $todo]} {
        set todo [symbology::labdata presets]
        after idle symbology::lab::Read
    }
}

proc symbology::lab::Read {} {
    variable index
    variable todo
    if {![llength $todo]} return
    set name [lindex $todo 0]
    set todo [lrange $todo 1 end]
    dict for {item where} [Draws $name] {
        if {![dict exists $index $item]} {dict set index $item $where}
    }
    if {[llength $todo]} {
        after 1 symbology::lab::Read
    }
    if {[symbology::state::get tab] ne "lab"} Offer
}

# The items that a preset draws: {KIND ID} -> {PRESET FEATURE}. The open
# feature of the editor stays as it is.
proc symbology::lab::Draws {name} {
    set keep [list]
    foreach v {model done undone first open} {lappend keep $v [set symbology::labmodel::$v]}
    symbology::labmodel::open $name
    set spec [symbology::labmodel::spec]
    foreach {v value} $keep {set symbology::labmodel::$v $value}
    set out {}
    # The user did not ask for this call, so the timings do not show it.
    if {[catch {engine::dbgQuiet engine::labPortray $spec {}} r]} {return {}}
    foreach f [dict get $r features] {
        if {[dict get $f id] eq "below"} continue
        foreach item [dict get $f items] {
            set key [list [dict get $item kind] [dict get $item id]]
            if {![dict exists $out $key]} {dict set out $key [list $name [dict get $f id]]}
        }
    }
    return $out
}

proc symbology::lab::presetof {kind id} {
    variable index
    if {[dict exists $index [list $kind $id]]} {return [dict get $index [list $kind $id]]}
    return {}
}

proc symbology::lab::FromItem {} {
    set where [presetof {*}[Item]]
    if {$where eq ""} return
    lassign $where preset id
    symbology::state::set tab lab
    symbology::lab::open [dict get [symbology::labdata preset $preset] class] $preset
    if {[symbology::labmodel::feature $id] ne ""} {Select $id}
    FocusForm
}
