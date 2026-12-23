# The feature editor: the Lab tab of the symbology app.
#
#   symbology::lab::create            ;# the shell calls it once
#   symbology::lab::open CLASS ?PRESET? ;# edits a class, or a preset of it
#   symbology::lab::result            ;# the last good result of the engine
#   symbology::lab::busy              ;# 1 while an edit waits for its result
#   symbology::lab::presetof KIND ID  ;# {PRESET FEATURE} that draws an item, or ""
#
# The browse pane has the ready examples, then the S-57 classes in groups
# with the presets below their class. The detail pane has two parts:
#
#   .pic   the picture of the features over their ground, a sentence with
#          the last change, the buttons for undo and for the size, and the
#          details for an expert (.expert), closed at the first start
#   .ask   the parts of the picture (one button for each feature), and one
#          row for each attribute of the selected part
#
# The questions of the class (labwords.tcl) show first. The other attributes
# are below the button "Show more". A label is in plain words, and its S-57
# acronym is in small type after it. The details have the ground, the zoom,
# the controls to add a feature or any attribute, the instructions of the
# rules, and the S-101 class with its attributes.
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
    # The size of the picture: 2 draws each symbol two times as large. With
    # fit 1, the size comes from the features and the well (Fit).
    variable size 3
    variable fit 1
    variable sizes {1 6}
    variable widest 1000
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
    # The acronyms of the questions that show first, and those that S-101
    # does not have. The rows of `unset` and `dropped` show when more is 1.
    variable top {}
    variable dropped {}
    variable more 0
    # 1 when the details for an expert show.
    variable details 0
    # {ID ACRONYM WAS} of the last edit, and the sentence of what it did.
    variable edit {}
    variable said {}
    # {VIEW PNG} of the picture in the well, and of the one before the last
    # edit. VIEW is all that the picture depends on, without the features.
    variable shot {}
    variable baseshot {}
    # The attribute whose list has an open field for one more value.
    variable adding {}
    # On a phone, one pane shows at a time: page or list. phone is 1 when
    # the page shows in place of the list.
    variable view page
    variable phone 0
    # 1 when the page has one column.
    variable narrow 0
    # The presets that have no small picture in the list yet.
    variable thumbs {}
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
    variable more [expr {[app::prefs get lab.more 0] eq "1"}]
    variable details [expr {[app::prefs get lab.details 0] eq "1"}]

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

    ttk::button .body.detail.head.list -text "\u2039 All examples" -command {symbology::lab::View list}
    bind . <Configure> {+if {"%W" eq "."} {symbology::lab::Phone}}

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
    bind $B.list <ButtonRelease-1> {after idle {symbology::lab::Tapped %x %y}}
    bind $B.list <Key-Return> {symbology::lab::Entered; break}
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
    if {$text eq ""} Examples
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
            -open [expr {$text ne ""}]
        incr n
        foreach {class name presets} $hits {
            $t insert $g end -id c:$class -text "$name  $class" -open [expr {$text ne ""}]
            foreach {p title} $presets {$t insert c:$class end -id p:$p -text $title}
            if {[llength $presets]} {$t insert c:$class end -id n:$class -text "Start with nothing set"}
        }
    }
    if {$n == 0} {$t configure -emptytext "No class and no preset matches \"$text\"."}
    if {$row ne "" && [$t exists $row]} {RevealRow $row} else Reveal
}

# The ready examples, the first group of the list. Each has a small picture,
# which the engine draws in idle time, one at a time.
proc symbology::lab::Examples {} {
    variable B
    variable thumbs
    $B.list insert {} end -id g:Examples -text "Start with an example" -open 1
    set thumbs {}
    dict for {p about} [symbology::labwords::examples] {
        $B.list insert g:Examples end -id e:$p -text [lindex $about 0]
        set img symbology::lab::thumb::$p
        if {$img in [image names]} {
            $B.list item e:$p -image $img
        } else {
            lappend thumbs $p
        }
    }
    after cancel symbology::lab::Thumb
    after 400 symbology::lab::Thumb
}

proc symbology::lab::Thumb {} {
    variable B
    variable thumbs
    if {![llength $thumbs]} return
    # The picture of the page is first.
    if {[busy] || [symbology::state::get tab] ne "lab"} {
        after 400 symbology::lab::Thumb
        return
    }
    set p [lindex $thumbs 0]
    set thumbs [lrange $thumbs 1 end]
    set spec [Quiet $p symbology::labmodel::spec]
    set far [expr {[lindex [dict get [symbology::labwords::examples] $p] 1] / 34.0}]
    set ratio [Ratio]
    if {![catch {engine::dbgQuiet engine::labPng $spec -size [list [expr {round(34 * $far)}] [expr {round(22 * $far)}]] \
            -at [symbology::labmodel::place] -zoom 13 -ratio [expr {$ratio / $far}] -mariner {text_names 0 show_light_descriptions 0 text_other 0}} png]} {
        image create photo symbology::lab::thumb::$p -data $png -density $ratio
        if {[$B.list exists e:$p]} {$B.list item e:$p -image symbology::lab::thumb::$p}
    }
    after 1 symbology::lab::Thumb
}

# Runs a command with a preset open. The open feature of the editor stays as
# it is.
proc symbology::lab::Quiet {preset args} {
    set keep {}
    foreach v {model done undone first open} {lappend keep $v [set symbology::labmodel::$v]}
    symbology::labmodel::open $preset
    set code [catch $args result]
    foreach {v value} $keep {set symbology::labmodel::$v $value}
    if {$code} {error $result}
    return $result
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
    set row [expr {[$B.list exists e:$preset] ? "e:$preset" : $preset ne "none" ? "p:$preset" :
        [$B.list exists n:$class] ? "n:$class" : "c:$class"}]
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
    # The acronym, and then the name.
    foreach field {0 1} {
        dict for {group rows} [symbology::labdata classes] {
            foreach row $rows {
                set class [lindex $row 0]
                if {[string match $typed* [string toupper [lindex $row $field]]] && [$B.list exists c:$class]} {
                    $B.list selection set [list c:$class]
                    $B.list focus c:$class
                    $B.list see c:$class
                    return 1
                }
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
        p:* - e:* {
            set class [dict get [symbology::labdata preset $name] class]
            set preset $name
        }
        default return
    }
    if {[symbology::labmodel::ready] && $class eq [symbology::labmodel::get class]
            && $preset in [list {} [symbology::labmodel::get preset]]} return
    Start $class $preset
}

# A click on a row: on a phone, its page shows. A class with presets opens
# them. The arrow keys do not show the page, so they go through the list.
proc symbology::lab::Tapped {x y} {
    variable B
    set row [$B.list identify row $x $y]
    if {$row eq "" || $row ne [lindex [$B.list selection] 0] || [llength [$B.list children $row]]} return
    OpenNow
    View page
}

# Enter opens the row, and the focus goes to the form.
proc symbology::lab::Entered {} {
    OpenNow
    View page
    FocusForm
}

# Opens a pick that waits for its delay.
proc symbology::lab::OpenNow {} {
    variable opentimer
    if {$opentimer ne ""} OpenPicked
}

# The detail: the picture with its sentence and buttons, the details for an
# expert below it, and the questions beside it.
proc symbology::lab::Page {} {
    variable D
    variable zooms
    frame $D.main -borderwidth 0
    ztk::class $D.main add labmain
    set p $D.main.pic
    frame $p -borderwidth 0
    ztk::class $p add labpic

    frame $p.well -borderwidth 0
    ztk::class $p.well add labwell
    pack propagate $p.well 0
    canvas $p.well.pic -borderwidth 0 -highlightthickness 0 -width 100 -height 80
    ztk::accessible $p.well.pic -role img -name "The picture of the features"
    pack $p.well.pic -fill both -expand 1
    image create photo symbology::lab::photo
    ztk::draw create symbology::lab::drawing
    $p.well.pic create picture 0 0 -picture symbology::lab::drawing
    bind $p.well <Configure> symbology::lab::DrawSoon
    # The size of the picture, in its corner, as on a map.
    set z $p.well.size
    frame $z -borderwidth 0
    ztk::class $z add labsize
    ztk::accessible $z -name "The size of the picture" -role group
    ttk::button $z.smaller -text "\u2212" -width 2 -command {symbology::lab::Resize -1}
    ttk::label $z.now -text "" -anchor center -width 3
    ttk::button $z.larger -text "+" -width 2 -command {symbology::lab::Resize 1}
    pack $z.smaller $z.now $z.larger -side left
    foreach {name text} {smaller "Draw the symbols smaller" larger "Draw the symbols larger"} {
        ztk::tooltip $z.$name $text
        ztk::accessible $z.$name -name $text
        ztk::class $z.$name add step
    }
    ztk::tooltip $z.now "1\u00d7 is the size on a chart"
    place $z -relx 1 -rely 1 -x -8 -y -8 -anchor se
    trace add variable symbology::lab::size write {symbology::lab::DrawSoon}

    ttk::label $p.note -text "" -anchor w -justify left
    ztk::class $p.note add labnote
    ztk::accessible $p.note -role status
    Wrap $p.note

    set b $p.bar
    frame $b -borderwidth 0
    ztk::class $b add labbar
    foreach {name text command tip} {
        undo Undo {symbology::lab::Undo undo} lab-undo
        redo Redo {symbology::lab::Undo redo} lab-redo
        reset {Start over} symbology::lab::Reset {}
    } {
        ttk::button $b.$name -text $text -command $command
        ztk::tooltip $b.$name [expr {$tip eq "" ? "Back to the values of the start" : [ztk::shortcut tip $tip]}]
    }
    frame $b.space -borderwidth 0 -height 1
    ztk::class $b.space add space
    ttk::button $b.details -command {symbology::lab::Details}
    ztk::tooltip $b.details "The water below, the zoom, more parts, any attribute, and what the S-101 rules draw"

    # The details for an expert.
    set e $p.expert
    frame $e -borderwidth 0
    ztk::class $e add labexpert
    ztk::accessible $e -name "The details" -role region
    ttk::label $e.about -text "" -anchor w -justify left
    ztk::class $e.about add about
    Wrap $e.about 4

    frame $e.view -borderwidth 0
    ztk::class $e.view add labbar
    ttk::label $e.view.groundlabel -text "Below it"
    ttk::combobox $e.view.ground -state readonly -width 20 \
        -values [concat [list "Usual ground"] [lmap g [symbology::ground list] {
            symbology::ground label [dict get $g token]
        }]]
    ztk::accessible $e.view.ground -name "The ground below the feature"
    ztk::tooltip $e.view.ground "The water or the land below the feature (F4)"
    bind $e.view.ground <<ComboboxSelected>> symbology::lab::GroundPicked
    ttk::label $e.view.zoomlabel -text "Chart zoom"
    ttk::spinbox $e.view.zoom -from [lindex $zooms 0] -to [lindex $zooms 1] -increment 1 \
        -width 3 -textvariable symbology::lab::zoom
    ztk::accessible $e.view.zoom -name "Chart zoom"
    ztk::tooltip $e.view.zoom "A larger zoom shows a smaller piece of the chart. The symbols keep their size."
    trace add variable symbology::lab::zoom write {symbology::lab::DrawSoon}

    frame $e.stack -borderwidth 0
    ztk::class $e.stack add labbar
    ttk::combobox $e.stack.add -placeholder "Add a part" -width 16
    ztk::class $e.stack.add add labadd
    ztk::accessible $e.stack.add -name "Add a part" \
        -description "Pick a kind of feature, or type its S-57 acronym and press Enter."
    ztk::tooltip $e.stack.add "Add a light, a topmark, or another feature at the same place: pick it, or type its S-57 acronym and press Enter"
    bind $e.stack.add <<ComboboxSelected>> symbology::lab::AddFeature
    bind $e.stack.add <Key-Return> {symbology::lab::AddFeature; break}
    ttk::button $e.stack.remove -text "Remove this part" -command symbology::lab::RemoveFeature
    ztk::tooltip $e.stack.remove "Remove the selected part (Del)"
    frame $e.stack.geo -borderwidth 0
    ztk::accessible $e.stack.geo -name "Geometry" -role radiogroup
    ttk::entry $e.stack.hand -placeholder "Any attribute, such as SORIND" -width 14
    ztk::accessible $e.stack.hand -name "Add an attribute by its S-57 acronym"
    ztk::tooltip $e.stack.hand "Type the acronym of an S-57 attribute, and press Enter. It goes in the list of values."
    bind $e.stack.hand <Key-Return> {symbology::lab::AddAttribute; break}
    ttk::button $e.stack.addhand -text "Add" -command symbology::lab::AddAttribute
    ztk::accessible $e.stack.addhand -name "Add the attribute"

    ttk::notebook $e.out -takefocus 1
    ztk::class $e.out add labout
    ztk::accessible $e.out -name "The result of the rules"
    foreach {page label} {instructions Instructions s101 {S-101 feature}} {
        set f $e.out.$page
        frame $f -borderwidth 0
        ttk::treeview $f.tree -show tree -columns {value mark} -selectmode browse -takefocus 1
        ztk::accessible $f.tree -name $label
        $f.tree column #0 -width 160 -minwidth 90 -stretch 0
        $f.tree column value -width 200 -minwidth 90 -stretch 1
        $f.tree column mark -width 190 -minwidth 40 -stretch 0
        ttk::scrollbar $f.bar -orient vertical -takefocus 0 -command [list $f.tree yview]
        $f.tree configure -yscrollcommand [list $f.bar set]
        pack $f.bar -side right -fill y
        pack $f.tree -side left -fill both -expand 1
        $e.out add $f -text $label
    }

    # The questions.
    set q $D.main.ask
    frame $q -borderwidth 0
    ztk::class $q add labask
    frame $q.parts -borderwidth 0
    ztk::class $q.parts add labstack
    ztk::accessible $q.parts -name "The parts of the picture" -role radiogroup
    frame $q.rows -borderwidth 0
    ztk::class $q.rows add labrows
    ztk::accessible $q.rows -name "The values" -role form
    ttk::button $q.rows.more -command symbology::lab::More
    ztk::class $q.rows.more add link
    bindtags $q.rows.more [linsert [bindtags $q.rows.more] 0 LabInput]
    bind $q.rows.more <Key-Return> {%W invoke; break}
    frame $q.rows.find -borderwidth 0
    ttk::entry $q.rows.find.text -placeholder "Find a value"
    ztk::accessible $q.rows.find.text -name "Find a value"
    pack $q.rows.find.text -fill x
    bind $q.rows.find.text <KeyRelease> symbology::lab::Find

    Tags
    bind . <<SchemeChanged>> {+symbology::lab::Tags}
    bind $D <Configure> {if {"%W" eq $symbology::lab::D} {symbology::lab::Shape %w %h}}
    Opened
}

# Opens or closes the details. The app keeps the choice.
proc symbology::lab::Details {{open ""}} {
    variable details
    set details [expr {$open eq "" ? !$details : bool($open)}]
    app::prefs set lab.details [expr {$details ? 1 : 0}]
    Opened
    if {![symbology::labmodel::ready]} return
    Stack
    # The codes of the values come and go with the details.
    variable inputs
    variable effects
    set class [dict get [symbology::labmodel::feature [symbology::labmodel::get sel]] class]
    dict for {a w} $inputs {
        if {[winfo class $w] ne "TCombobox"} continue
        set same [expr {[dict exists $effects $a same] ? [dict get $effects $a same] : ""}]
        $w configure -values [Choices [Info $class $a] $same]
    }
    Fill
}

# The values of a list, with a mark on those that draw the same as the
# value now.
proc symbology::lab::Choices {info {same {}}} {
    set a [dict get $info acronym]
    set out {}
    dict for {c name} [dict get $info values] {
        lappend out "[Shown $a $c $name][expr {$c in $same ? " (same picture)" : ""}]"
    }
    return $out
}

proc symbology::lab::Opened {} {
    variable D
    variable details
    variable narrow
    # One column has no room for the questions below the details.
    ztk::class $D.main.ask [expr {$details && $narrow ? "add" : "remove"}] gone
    ztk::class $D.main.pic.expert [expr {$details ? "remove" : "add"}] gone
    $D.main.pic.bar.details configure -text [expr {$details ? "Hide details" : "Details"}]
    ztk::accessible $D.main.pic.bar.details -description [expr {$details ? "The details are open." : "The details are closed."}]
}

# Opens or closes the questions that do not show first. The app keeps the
# choice.
proc symbology::lab::More {{open ""}} {
    variable D
    variable more
    set was $more
    set more [expr {$open eq "" ? !$more : bool($open)}]
    if {$more == $was} return
    app::prefs set lab.more [expr {$more ? 1 : 0}]
    $D.main.ask.rows.find.text delete 0 end
    ShowRows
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
    variable narrow [expr {$w < 620}]
    foreach f [list $D.main $D.main.pic $D.main.ask] {ztk::class $f [expr {$narrow ? "add" : "remove"}] narrow}
    Opened
    ztk::class $D.main.pic.expert.out [expr {$h < 400 ? "add" : "remove"}] gone
}

# Shows the list or the page on a phone: one column has no room for both.
proc symbology::lab::View {pane} {
    variable view $pane
    Phone
    if {$pane eq "list"} {focus $symbology::lab::B.list}
}

# The page of the Lab in place of the list, in a window with one column (the
# limit is that of symbology.css).
proc symbology::lab::Phone {} {
    variable view
    variable phone
    set small [expr {[winfo width .] < 760 && [winfo width .] > 1}]
    set want [expr {$small && $view eq "page" && [symbology::state::get tab] eq "lab"}]
    if {$want == $phone} return
    set phone $want
    ztk::class .body.detail [expr {$want ? "add" : "remove"}] labpage
    symbology::splitter::wide .body.split $want
    # The way back and "Copy link" are in one row, and a long title breaks.
    set h .body.detail.head
    if {$want} {
        pack forget $h.copy
        pack $h.list -side top -anchor w -pady {0 6} -before $h.id
        place $h.copy -relx 1 -rely 0 -anchor ne
    } else {
        pack forget $h.list
        place forget $h.copy
        pack $h.copy -side right -anchor n -before [lindex [pack slaves $h] 0]
    }
    foreach w {id desc} {$h.$w configure -wraplength [expr {$want ? [winfo width .] - 32 : 0}]}
}

# The colours of the marks. A tag of a treeview has no CSS.
proc symbology::lab::Tags {} {
    variable D
    set c [symbology::theme colors [app::theme]]
    foreach page {instructions s101} {
        set t $D.main.pic.expert.out.$page.tree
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
    variable said {}
    variable edit {}
    variable adding {}
    variable fit 1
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
        Phone
        return
    }
    if {$key eq "tab"} {variable view page}
    Phone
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
    if {$preset ne "none"} {
        set title [dict get [symbology::labdata preset $preset] title]
        set text "Change a value, and the chart draws it again."
    } else {
        set title [dict get [concat [list name $class] [symbology::labdata class $class]] name]
        set text "Nothing is set yet. Set a value, and the chart draws it."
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

# The name of a part: "Green light", "Topmark", or "Water, 2 to 10 m".
proc symbology::lab::Short {f} {
    set class [dict get $f class]
    set attrs [dict get $f attrs]
    return [symbology::labwords::part $class \
        [dict get [concat [list name $class] [symbology::labdata class $class]] name] $attrs [Colours $class $attrs]]
}

# The names of the colours of a feature, in order.
proc symbology::lab::Colours {class attrs} {
    if {![dict exists $attrs COLOUR]} {return {}}
    lmap c [split [dict get $attrs COLOUR] ,] {Meaning $class COLOUR $c}
}

proc symbology::lab::Stack {} {
    variable D
    variable faults
    set s $D.main.ask.parts
    set names [lmap f [symbology::labmodel::features] {Short $f}]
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
        # Two parts with one name have a number.
        set text [Short $f]
        if {[llength [set same [lsearch -all -exact $names $text]]] > 1} {
            append text " [expr {[lsearch -exact $same [lsearch -exact -index 1 [symbology::labmodel::features] $id]] + 1}]"
        }
        if {[lsearch -exact -index 0 $faults $id] >= 0} {append text "  !"}
        $w configure -text $text \
            -takefocus [expr {$id eq [symbology::labmodel::get sel]}]
        ztk::tooltip $w "[dict get $f class]: [dict get [concat {name {}} [symbology::labdata class [dict get $f class]]] name]"
        # The ground area stays last. It is a part for an expert.
        flex $w -order [expr {$id eq "below" ? 99 : 1}]
        if {$id eq "below"} {
            variable details
            ztk::class $w [expr {$details || $id eq [symbology::labmodel::get sel] ? "remove" : "add"}] gone
        }
    }
    # One part needs no choice.
    set n 0
    foreach w [winfo children $s] {if {"gone" ni [ztk::class $w]} {incr n}}
    ztk::class $s [expr {$n < 2 ? "add" : "remove"}] gone
}

proc symbology::lab::Select {id} {
    if {$id eq [symbology::labmodel::get sel]} return
    symbology::labmodel::select $id
    # The line below the picture is about the selected part.
    Tell {}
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
    focus $D.main.ask.parts.b_$id
}

proc symbology::lab::AddFeature {} {
    variable D
    set text [$D.main.pic.expert.stack.add get]
    set class {}
    foreach word [Words $text] {
        if {[symbology::labdata class [string toupper $word]] ne ""} {
            set class [string toupper $word]
            break
        }
    }
    if {$class eq ""} {set class [string toupper [lindex [Words $text] 0]]}
    if {$class eq ""} return
    $D.main.pic.expert.stack.add set {}
    if {[symbology::labdata class $class] eq "" && [catch {engine::attributes $class}]} {
        Note "No S-57 class [string range $class 0 20]." alert
        return
    }
    set id [symbology::labmodel::add $class]
    Tell "[Short [symbology::labmodel::feature $id]] is a new part of the picture."
    Refresh 1
    Now
    FocusForm
}

proc symbology::lab::RemoveFeature {} {
    set id [symbology::labmodel::get sel]
    set name [Short [symbology::labmodel::feature $id]]
    if {![symbology::labmodel::remove $id]} return
    Tell "$name is no longer in the picture."
    Refresh 1
    Now
    FocusPart
}

# The focus goes to the button of the selected part, or to the first answer
# when one part shows no buttons.
proc symbology::lab::FocusPart {} {
    variable D
    set w $D.main.ask.parts.b_[symbology::labmodel::get sel]
    update idletasks
    if {[winfo viewable $w]} {focus $w} else FocusForm
}

# Shows a sentence for a change that is not the edit of an attribute.
proc symbology::lab::Tell {text} {
    variable said $text
    variable edit {}
}

proc symbology::lab::Buttons {} {
    variable D
    variable geometry
    foreach what {undo redo} {
        $D.main.pic.bar.$what state [expr {[symbology::labmodel::can $what] ? "!disabled" : "disabled"}]
    }
    $D.main.pic.bar.reset state [expr {[symbology::labmodel::modified] ? "!disabled" : "disabled"}]
    set f [symbology::labmodel::feature [symbology::labmodel::get sel]]
    set class [dict get $f class]
    $D.main.pic.expert.stack.remove state [expr {[symbology::labmodel::removable [dict get $f id]] ? "!disabled" : "disabled"}]
    set values {}
    foreach c [symbology::labdata related [symbology::labmodel::get class]] {
        lappend values "[dict get [symbology::labdata class $c] name]  $c"
    }
    $D.main.pic.expert.stack.add configure -values $values

    # The geometry: a control only when the class permits more than one.
    set g $D.main.pic.expert.stack.geo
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
        $D.main.pic.expert.view.ground set "Other depths"
    } elseif {[symbology::labmodel::get ground] eq "usual"} {
        $D.main.pic.expert.view.ground set "Usual: [string tolower [symbology::ground name $token] 0 0]"
    } else {
        $D.main.pic.expert.view.ground set [symbology::ground label $token]
    }
}

proc symbology::lab::GeometryPicked {} {
    variable geometry
    if {[symbology::labmodel::prim [symbology::labmodel::get sel] $geometry]} {
        Tell "It is now [dict get {P {a point} L {a line} A {an area} S soundings} $geometry]."
        Refresh
        Later
    }
}

# A pick of a ground puts back its depths, also when it is the ground of
# before and an edit changed the depths.
proc symbology::lab::GroundPicked {} {
    variable D
    set i [$D.main.pic.expert.view.ground current]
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
        set name [symbology::ground name [symbology::labmodel::token]]
        # The Grounds page of another tab sets the ground too.
        if {[symbology::state::get tab] eq "lab"} {Tell "Below it is now [string tolower $name 0 0]."}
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
    variable inputs
    variable extra
    variable effects
    variable effectkey
    variable unset
    variable sorted
    variable top
    variable dropped
    variable adding {}
    set sorted 0
    set effects {}
    set effectkey {}
    set r $D.main.ask.rows
    foreach w [winfo children $r] {
        if {[winfo name $w] ni {more find}} {destroy $w}
    }
    flex scroll $r 0 0
    set f [symbology::labmodel::feature [symbology::labmodel::get sel]]
    set id [dict get $f id]
    set class [dict get $f class]
    set attrs [dict get $f attrs]
    set all [dict get [Schema $class] attributes]
    # The questions of the class, those with an answer first. A class with
    # no questions has its values first, and First adds to them.
    set top {}
    set ask [symbology::labwords::questions $class]
    if {![llength $ask]} {set ask [dict keys $attrs]}
    foreach have {1 0} {
        foreach a $ask {
            if {[dict exists $attrs $a] == $have && ($have || [dict exists $all $a])} {lappend top $a}
        }
    }
    if {[dict exists $extra $id]} {
        foreach a [dict get $extra $id] {if {$a ni $top} {lappend top $a}}
    }
    set unset {}
    set dropped {}
    foreach a [dict keys $attrs] {if {$a ni $top} {lappend unset $a}}
    dict for {a info} $all {
        if {$a in $top || $a in $unset} continue
        if {[dict get $info source] eq "dropped"} {lappend dropped $a} else {lappend unset $a}
    }
    set inputs {}
    foreach a [concat $top $unset $dropped] {Row $class $a}
    if {[llength $dropped]} {
        ttk::label $r.h1 -text "Not in S-101, so no change of the picture" -anchor w -justify left
        ztk::class $r.h1 add group
    }
    if {![dict size $all]} {
        ttk::label $r.none -justify left -wraplength 280 -anchor w -text \
            "This tile57 has no list of values for $class. Add an attribute by its acronym in the details."
        ztk::class $r.none add about
    }
    $r.find.text delete 0 end
    Arrange
    Fill
}

# The order of the rows on the screen: the questions, the button "Show
# more", and the rows below it.
proc symbology::lab::Arrange {} {
    variable D
    variable shown
    variable top
    variable unset
    variable dropped
    set r $D.main.ask.rows
    set shown [concat $top $unset $dropped]
    set i 0
    foreach a $top {flex $r.r_$a -order [incr i]}
    flex $r.more -order [incr i]
    flex $r.find -order [incr i]
    foreach a $unset {flex $r.r_$a -order [incr i]}
    if {[winfo exists $r.h1]} {flex $r.h1 -order [incr i]}
    foreach a $dropped {flex $r.r_$a -order [incr i]}
    # Tab goes into the form at its first child: the first question.
    raise $r.more
    ShowRows
}

# Shows the rows of the first questions, and the others when they are open.
# A row with a fault shows always. A text in the field "Find a value"
# keeps the rows that match it.
proc symbology::lab::ShowRows {} {
    variable D
    variable shown
    variable top
    variable unset
    variable dropped
    variable more
    variable faults
    set r $D.main.ask.rows
    set sel [symbology::labmodel::get sel]
    set class [dict get [symbology::labmodel::feature $sel] class]
    # With no first question, the others are the form.
    set open [expr {$more || ![llength $top]}]
    set text [expr {$open ? [string tolower [string trim [$r.find.text get]]] : ""}]
    foreach a $shown {
        if {$text ne ""} {
            set hit [Match $text "$a [Label $class $a] [dict get [Info $class $a] name]"]
        } else {
            set hit [expr {$open || $a in $top || [lsearch -exact -index 1 [lsearch -all -inline -exact -index 0 $faults $sel] $a] >= 0}]
        }
        ztk::class $r.r_$a [expr {$hit ? "remove" : "add"}] gone
    }
    if {[winfo exists $r.h1]} {ztk::class $r.h1 [expr {$open && $text eq "" ? "remove" : "add"}] gone}
    set n [expr {[llength $unset] + [llength $dropped]}]
    ztk::class $r.find [expr {$open && $n > 6 ? "remove" : "add"}] gone
    ztk::class $r.more [expr {$n && [llength $top] ? "remove" : "add"}] gone
    $r.more configure -text [expr {$more ? "Show fewer" : "Show $n more"}]
}

# The plain label of an attribute.
proc symbology::lab::Label {class a} {
    return [symbology::labwords::label $a [dict get [Info $class $a] name]]
}

# One row: the plain label with the acronym, the input with its unit, a
# button that clears the value, and the lines for a hint, a fault, and the
# effect.
proc symbology::lab::Row {class a} {
    variable D
    variable inputs
    set info [Info $class $a]
    set label [Label $class $a]
    set w $D.main.ask.rows.r_$a
    frame $w -borderwidth 0
    ztk::class $w add labrow
    frame $w.head -borderwidth 0
    ztk::class $w.head add labhead
    ttk::label $w.head.name -text $label -anchor w
    ztk::class $w.head.name add attrname
    ttk::label $w.head.acr -text $a -anchor w
    ztk::class $w.head.acr add acr
    set type [dict get $info type]
    set values [dict get $info values]
    frame $w.in -borderwidth 0
    ztk::class $w.in add labin
    set items [Choices $info]
    switch -- $type {
        enum {
            # Only a value of the list: a typed text has no meaning here.
            ttk::combobox $w.in.v -values $items -width 12 -placeholder "Pick one" -state readonly \
                -textvariable symbology::lab::V($a)
        }
        list {
            frame $w.in.chips -borderwidth 0
            ztk::class $w.in.chips add chips
            ztk::accessible $w.in.chips -name $label -role list
            ttk::combobox $w.in.v -values $items -width 12 -placeholder "Pick one" -state readonly
            bind $w.in.v <<ComboboxSelected>> [list symbology::lab::ChipAdd $a]
            bind $w.in.v <Key-Return> "[list symbology::lab::ChipAdd $a]; break"
        }
        integer - float {
            lassign [symbology::labmodel::range $a] min max step
            ttk::spinbox $w.in.v -width 8 -placeholder "Not set" -increment $step \
                -from [expr {$min eq "" ? -1000 : $min}] -to [expr {$max eq "" ? 10000000 : $max}] \
                -textvariable symbology::lab::V($a)
        }
        default {
            ttk::entry $w.in.v -width 12 -textvariable symbology::lab::V($a) \
                -placeholder [expr {[symbology::labmodel::date $a] ? "YYYYMMDD" : "Not set"}]
        }
    }
    set unit [dict get $info unit]
    ttk::label $w.unit -text $unit -anchor w
    ztk::class $w.unit add unit
    ttk::button $w.clear -text "\u00d7" -width 2 -takefocus 0 \
        -command [list symbology::lab::Clear $a]
    ztk::class $w.clear add clear
    ztk::tooltip $w.clear "Clear this value (Ctrl+Del)"
    ztk::accessible $w.clear -name "Clear $label"
    if {[set hint [symbology::labwords::hint $a]] ne ""} {
        ttk::label $w.hint -text $hint -anchor w -justify left
        ztk::class $w.hint add hint
        Wrap $w.hint 2
    }
    ttk::label $w.fault -text "" -anchor w -justify left
    ztk::class $w.fault add fault
    ztk::class $w.fault add gone
    ztk::accessible $w.fault -role alert
    Wrap $w.fault
    frame $w.effect -borderwidth 0
    ztk::class $w.effect add effect
    ztk::class $w.effect add gone

    ztk::accessible $w.in.v -name "$label, $a[expr {$unit eq {} ? {} : ", $unit"}]"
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
    # The code, the plain name, or the name of S-57.
    set a [string range [winfo name [winfo parent [winfo parent $w]]] 2 end]
    set class [dict get [symbology::labmodel::feature [symbology::labmodel::get sel]] class]
    set i 0
    dict for {c name} [dict get [Info $class $a] values] {
        foreach v [list "$c $name" $name [symbology::labwords::name $a $c $name]] {
            if {[string first $text [string tolower $v]] == 0} {
                $w current $i
                return 1
            }
        }
        incr i
    }
    return 1
}

# A value in a list: its plain name, and its code when the details are open.
proc symbology::lab::Shown {a code name} {
    variable details
    return [symbology::labwords::[expr {$details ? "value" : "name"}] $a $code $name]
}

# The code of a text in a field: a value of the list, or what a person typed.
proc symbology::lab::CodeOf {info text} {
    set text [string trim [symbology::labwords::code $text]]
    dict for {c name} [dict get $info values] {
        if {[symbology::labwords::name [dict get $info acronym] $c $name] eq $text} {return $c}
    }
    return [symbology::labmodel::code [dict get $info values] $text]
}

proc symbology::lab::Text {info value} {
    if {[dict get $info type] eq "enum" && [dict exists $info values $value]} {
        return [Shown [dict get $info acronym] $value [dict get $info values $value]]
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
            variable top
            Row $class $a
            lappend top $a
            Arrange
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
        return [CodeOf $info $text]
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
    set text "S-57 class $class: [llength [dict get $info attributes]] attributes, [dict size [dict get $f attrs]] set."
    set r [Of $good [dict get $f id]]
    if {$r ne "" && [dict get $r s101 class] ne ""} {
        append text " S-101 class: [dict get $r s101 class]."
    } elseif {$class eq "TOPMAR"} {
        append text " S-101 has the topmark as an attribute of the buoy or beacon."
    }
    if {$good ne ""} {append text " [Drawn]"}
    $D.main.pic.expert.about configure -text $text
}

# The marks of a row: a value that is not the one of the start, and an
# attribute with a value.
proc symbology::lab::Mark {a} {
    variable D
    set w $D.main.ask.rows.r_$a
    set id [symbology::labmodel::get sel]
    set changed [symbology::labmodel::changed $id $a]
    ztk::class $w.head.acr [expr {$changed ? "add" : "remove"}] changed
    $w.head.acr configure -text [expr {$changed ? "$a changed" : $a}]
    set value [symbology::labmodel::value $id $a]
    $w.clear state [expr {$value eq "" ? "disabled" : "!disabled"}]
    ztk::class $w.clear [expr {$value eq "" ? "add" : "remove"}] unused
}

proc symbology::lab::Edited {name a op} {
    variable V
    variable filling
    if {$filling} return
    if {[string match {*(same picture)} $V($a)]} {after idle [list symbology::lab::Tidy $a]}
    set id [symbology::labmodel::get sel]
    set info [Info [dict get [symbology::labmodel::feature $id] class] $a]
    Change $a [Value $info $V($a)]
}

proc symbology::lab::Change {a value} {
    variable edit
    set id [symbology::labmodel::get sel]
    # The keys of one value are one edit.
    set was [expr {$symbology::labmodel::open eq [list $id $a] && [lrange $edit 0 1] eq [list $id $a] ?
        [lindex $edit 2] : [symbology::labmodel::value $id $a]}]
    if {![symbology::labmodel::set $id $a $value]} return
    set edit [list $id $a $was]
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
    FocusRow $a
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
    variable adding
    symbology::labmodel::settle
    if {$timer ne ""} Now
    ShowFaults
    if {$adding ne ""} {after idle symbology::lab::AddingEnds}
}

proc symbology::lab::Wheel {delta} {
    variable D
    lassign [flex scroll $D.main.ask.rows] x y
    flex scroll $D.main.ask.rows $x [expr {max(0, $y - $delta * 48 / 120)}]
}

# The next stop of Tab in the form after W, or the one before. 0: Tab
# leaves the form.
proc symbology::lab::Tab {w dir} {
    variable D
    variable shown
    variable top
    variable inputs
    set stops {}
    set last [lindex $top end]
    set button $D.main.ask.rows.more
    if {"gone" in [ztk::class $button]} {set last {}}
    foreach a $shown {
        set row $D.main.ask.rows.r_$a
        if {"gone" ni [ztk::class $row]} {
            # The chips are one stop: the one of the last visit.
            if {[winfo exists $row.in.chips]} {
                foreach chip [winfo children $row.in.chips] {
                    if {$chip eq $w || (![string match $row.in.chips.* $w] && [$chip cget -takefocus])} {lappend stops $chip}
                }
            }
            if {"gone" ni [ztk::class [dict get $inputs $a]]} {lappend stops [dict get $inputs $a]}
            if {[winfo exists $row.effect.go]} {lappend stops $row.effect.go}
        }
        if {$a eq $last} {lappend stops $button}
    }
    set to [lindex $stops [expr {[lsearch -exact $stops $w] + $dir}]]
    if {$to eq ""} {
        # The order of the children is not the order on the screen. Go to the
        # first widget out of the form.
        set next [expr {$dir > 0 ? "tk_focusNext" : "tk_focusPrev"}]
        set to [$next $w]
        while {$to ne $w && [string match $D.main.ask.rows.* $to]} {set to [$next $to]}
        if {$to eq $w} {return 0}
    }
    focus $to
    return 1
}

proc symbology::lab::FocusForm {} {
    variable shown
    if {[llength $shown]} {FocusRow [lindex $shown 0]}
}

# The focus goes to the answer of a row: its input, or the first value of a
# list. A row that does not show comes into view.
proc symbology::lab::FocusRow {a} {
    variable D
    variable inputs
    variable top
    if {$a ni $top} {More 1}
    set w [dict get $inputs $a]
    set chip $D.main.ask.rows.r_$a.in.chips.c0
    if {"gone" in [ztk::class $w] && [winfo exists $chip]} {set w $chip}
    update idletasks
    focus $w
}

proc symbology::lab::Find {} {
    ShowRows
}

proc symbology::lab::AddAttribute {} {
    variable D
    variable extra
    variable shown
    variable inputs
    set a [string toupper [string trim [$D.main.pic.expert.stack.hand get]]]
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
    $D.main.pic.expert.stack.hand delete 0 end
    FocusRow $a
}

# ---- an ordered list, such as COLOUR ------------------------------------------------

proc symbology::lab::Codes {a} {
    set v [symbology::labmodel::value [symbology::labmodel::get sel] $a]
    if {$v eq ""} {return {}}
    return [split $v ,]
}

# The chips of a list, one for each value, in order. A chip opens a menu
# that changes it. With one value or more, the field for a new value is not
# there until a person asks for one more.
proc symbology::lab::Chips {a {go {}}} {
    variable D
    variable inputs
    variable adding
    set class [dict get [symbology::labmodel::feature [symbology::labmodel::get sel]] class]
    set c $D.main.ask.rows.r_$a.in.chips
    set codes [Codes $a]
    # A focus in the chips stays in them.
    if {$go eq "" && [string match $c.c* [focus]]} {set go [string range [winfo name [focus]] 1 end]}
    foreach w [winfo children $c] {destroy $w}
    set width [ChipWidth $class $a]
    set i 0
    foreach code $codes {
        set w $c.c$i
        set name [symbology::labwords::name $a $code [Meaning $class $a $code]]
        ttk::menubutton $w -text $name -width $width -takefocus [expr {$i == 0}] -menu $w.m
        menu $w.m -tearoff 0 -postcommand [list symbology::lab::ChipMenu $a $i $w.m]
        if {$a eq "COLOUR" && [set img [Swatch $code]] ne ""} {
            $w configure -image $img -compound left
        }
        ztk::class $w add chip
        bind $w <Key-Tab> {if {[symbology::lab::Tab %W 1]} break}
        bind $w <Shift-Key-Tab> {if {[symbology::lab::Tab %W -1]} break}
        ztk::tooltip $w "Click to change it. Del removes it. Shift+Left and Shift+Right move it."
        ztk::accessible $w -name "[Label $class $a] [expr {$i + 1}] of [llength $codes]: $name" \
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
    if {[llength $codes]} {
        ttk::button $c.add -text "+" -width 2 -takefocus 0 -command [list symbology::lab::ChipMore $a]
        ztk::class $c.add add chip
        ztk::tooltip $c.add "Add one more"
        ztk::accessible $c.add -name "Add one more value of [Label $class $a]"
    }
    ztk::class $c [expr {[llength $codes] ? "remove" : "add"}] gone
    ztk::class [dict get $inputs $a] [expr {[llength $codes] && $adding ne $a ? "add" : "remove"}] gone
    [dict get $inputs $a] configure -placeholder [expr {[llength $codes] ? "Add one more" : "Pick one"}]
    if {$go ne ""} {ChipGo $a $go}
}

# The menu of a chip: each value of the list, and what else a chip can do.
# The width of a chip: that of the longest name in its menu, so that a
# new value moves nothing beside it. A list with sentences as names has a
# least width, and a longer name makes its own chip wider.
proc symbology::lab::ChipWidth {class a} {
    set most 0
    dict for {code name} [dict get [Info $class $a] values] {
        set most [expr {max($most, [string length [symbology::labwords::name $a $code $name]])}]
    }
    return -[expr {min($most, 18)}]
}

proc symbology::lab::ChipMenu {a i menu} {
    set class [dict get [symbology::labmodel::feature [symbology::labmodel::get sel]] class]
    $menu delete 0 end
    dict for {code name} [dict get [Info $class $a] values] {
        set options {}
        if {$a eq "COLOUR" && [set img [Swatch $code]] ne ""} {set options [list -image $img -compound left]}
        $menu add command -label [symbology::labwords::name $a $code $name] {*}$options \
            -command [list after idle [list symbology::lab::ChipPut $a $i $code]]
    }
    $menu add separator
    $menu add command -label "Add one more" -command [list after idle [list symbology::lab::ChipMore $a]]
    $menu add command -label "Remove" -command [list after idle [list symbology::lab::ChipRemove $a $i]]
}

proc symbology::lab::ChipPut {a i code} {
    ChipSet $a [lreplace [Codes $a] $i $i $code] $i
}

# Shows the field for one more value.
proc symbology::lab::ChipMore {a} {
    variable adding $a
    variable inputs
    ztk::class [dict get $inputs $a] remove gone
    update idletasks
    focus [dict get $inputs $a]
}

# The field for one more value goes away with the focus.
proc symbology::lab::AddingEnds {} {
    variable adding
    variable inputs
    if {$adding eq "" || ![dict exists $inputs $adding]} return
    set w [dict get $inputs $adding]
    if {[focus] eq $w || ![winfo exists $w]} return
    if {[llength [Codes $adding]]} {ztk::class $w add gone}
    set adding {}
}

proc symbology::lab::ChipGo {a i} {
    variable D
    variable inputs
    set n [llength [Codes $a]]
    if {$i >= $n} {set i [expr {$n - 1}]}
    if {$i < 0} {
        if {$n == 0} {
            update idletasks
            focus [dict get $inputs $a]
        }
        return
    }
    set c $D.main.ask.rows.r_$a.in.chips
    for {set k 0} {$k < $n} {incr k} {$c.c$k configure -takefocus [expr {$k == $i}]}
    focus $c.c$i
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
    # A name of the list can have a comma of its own.
    set text [$w get]
    foreach part [expr {$text in [$w cget -values] ? [list $text] : [split $text ,]}] {
        set code [CodeOf $info $part]
        if {$code ne ""} {lappend codes $code}
    }
    $w set {}
    if {[llength $codes] == [llength [Codes $a]]} return
    symbology::labmodel::settle
    # The field stays for one more value.
    if {[focus] eq $w} {variable adding $a}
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
    variable edit
    variable said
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
        if {$key eq "" || $key ne $step} {
            set base $good
            variable baseshot $symbology::lab::shot
        }
        set step $key
        set good $result
        set ran [list $spec $mariner]
        if {$edit ne ""} {set said [Say]}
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
        set w $D.main.ask.rows.r_$a
        set text [expr {[dict exists $here $a] ? [Plain $a [dict get $here $a]] : ""}]
        if {[$w.fault cget -text] ne $text} {
            $w.fault configure -text $text
            Describe $a
        }
        ztk::class $w.fault [expr {$text eq "" ? "add" : "remove"}] gone
        [dict get $inputs $a] state [expr {$text eq "" ? "!invalid" : "invalid"}]
    }
    Stack
    ShowRows
    if {[llength $faults]} {
        lassign [lindex $faults 0] id a text
        set where {}
        if {$id ne ""} {
            set f [symbology::labmodel::feature $id]
            if {$id ne $sel} {set where "[Short $f]: "}
            if {$a ne ""} {append where "[Label [dict get $f class] $a]: "}
        }
        Note "$where[Plain $a $text] The picture shows the last good values." alert
    } else {
        variable said
        Note [expr {$said ne "" ? $said : [Summary]}]
    }
    ztk::class $D.main.pic.well [expr {[llength $faults] ? "add" : "remove"}] stale
}

proc symbology::lab::Note {text {kind {}}} {
    variable D
    $D.main.pic.note configure -text $text
    ztk::class $D.main.pic.note [expr {$kind eq "alert" ? "add" : "remove"}] alert
    ztk::accessible $D.main.pic.note -role [expr {$kind eq "alert" ? "alert" : "status"}]
}

# A fault with no acronym in front: its field is beside it.
proc symbology::lab::Plain {a text} {
    if {$a ne "" && [string match "$a must *" $text]} {return "This [string range $text [string length $a]+1 end]"}
    return $text
}

# A value as a person reads it: "Red", "Red, White", or "6 s".
proc symbology::lab::Said {class a value} {
    if {$value eq ""} return
    set info [Info $class $a]
    set values [dict get $info values]
    set codes [expr {[dict get $info type] eq "list" ? [split $value ,] : [list $value]}]
    set text [join [lmap c $codes {
        expr {[dict exists $values $c] ? [symbology::labwords::name $a $c [dict get $values $c]] : $c}
    }] {, }]
    if {[dict get $info unit] ne ""} {
        append text [expr {[dict get $info unit] eq "\u00b0" ? "" : " "}] [dict get $info unit]
    }
    return $text
}

# The items of the features in a result, without the ground: the texts, or
# the rest.
proc symbology::lab::Items {result texts} {
    set out {}
    if {$result eq ""} {return $out}
    foreach f [dict get $result features] {
        foreach i [dict get $f items] {
            if {([dict get $i kind] eq "text") == $texts} {lappend out [list [dict get $f id] [dict get $i id]]}
        }
    }
    return $out
}

# What the last edit did: the attribute, the two values, and the change of
# the drawing between the two results. SAME is 1 or 0 when the two pictures are
# there: the picture has space for one text at a place, and tile57 draws some
# parts with no rule, so the results alone do not say if the picture changed.
proc symbology::lab::Say {{same {}}} {
    variable edit
    variable good
    variable base
    lassign $edit id a was
    set f [symbology::labmodel::feature $id]
    if {$f eq ""} return
    set class [dict get $f class]
    set now [symbology::labmodel::value $id $a]
    set effect {}
    set text {}
    # tile57 draws a sounding with no rule.
    if {$base ne "" && $class ne "SOUNDG"} {
        set equal 1
        foreach g [dict get $good features] {
            if {[dict get $g instructions] ne [dict get [concat {instructions {}} [Of $base [dict get $g id]]] instructions]} {set equal 0}
        }
        set texts [Items $good 1]
        set fresh {}
        foreach t $texts {if {$t ni [Items $base 1]} {lappend fresh [TextOf [lindex $t 1]]}}
        if {$equal} {
            set effect [expr {$same eq "0" ? "drawing" : "same"}]
        } elseif {[Items $good 0] ne [Items $base 0]} {
            set effect symbol
        } elseif {[llength $fresh]} {
            set effect text
            set text [lindex $fresh 0]
        } elseif {[llength $texts] < [llength [Items $base 1]]} {
            set effect notext
        } else {
            set effect drawing
        }
        if {$same eq "1"} {set effect [expr {$effect eq "text" ? "hidden" : "same"}]}
    }
    return [symbology::labwords::said [Label $class $a] [Said $class $a $was] [Said $class $a $now] $effect $text]
}

# The text on the chart: the rules give the name of a buoy as "by NAME".
proc symbology::lab::TextOf {id} {
    regsub {^(by|bn|Bn) } $id {} id
    return $id
}

# What the picture shows, in plain words: the meaning of the text of a
# light, or the names of the symbols.
proc symbology::lab::Summary {} {
    variable good
    if {$good eq ""} return
    set sel [symbology::labmodel::get sel]
    set f [symbology::labmodel::feature $sel]
    set r [Of $good $sel]
    if {$r eq ""} return
    foreach e [dict get $r trace] {
        if {[dict get $e event] eq "err"} {return "The rule for this part failed. [dict get $e message]"}
    }
    set class [dict get $f class]
    set attrs [dict get $f attrs]
    set texts {}
    set names {}
    foreach i [dict get $r items] {
        switch -- [dict get $i kind] {
            text {
                # The group 23 has the text of a light, and not its name. It
                # also has the direction of a directional light: "045 deg".
                if {[dict get $i viewing_group] == 23 && ![string match "* deg" [dict get $i id]]} {lappend texts [TextOf [dict get $i id]]}
            }
            symbol {
                set d [engine::item symbol [dict get $i id]]
                if {$d ne "" && [dict get $d description] ni $names} {lappend names [dict get $d description]}
            }
        }
    }
    if {$class eq "LIGHTS" && [llength $texts]} {
        set kind [expr {[dict exists $attrs LITCHR] ? [Meaning $class LITCHR [dict get $attrs LITCHR]] : ""}]
        return "\"[lindex $texts 0]\" on the chart means: [symbology::labwords::light $attrs [Colours $class $attrs] $kind]."
    }
    if {[llength $names]} {return "Symbol: [join $names {, and }]."}
    if {[llength [dict get $r items]] || $class eq "SOUNDG"} {return "This is how the chart shows it."}
    if {$class eq "TOPMAR"} {return "The buoy or beacon draws its topmark."}
    return "The chart shows nothing for this part."
}

# What the rules drew, for an expert.
proc symbology::lab::Drawn {} {
    variable good
    set ids {}
    foreach f [dict get $good features] {
        if {[dict get $f id] eq "below"} continue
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
    return "The rules draw [join $ids {, }]."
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
    set t $D.main.pic.expert.out.instructions.tree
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
    if {$first ne ""} {$t see $first} else {$t yview moveto 0}

    set t $D.main.pic.expert.out.s101.tree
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
        set w $D.main.ask.rows.r_$a.head.name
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
    variable top
    variable unset
    # A class with no questions of its own shows the attributes that the
    # rules read, up to 6.
    if {![llength [symbology::labwords::questions $class]]} {
        foreach a $unset {
            if {[llength $top] >= 6} break
            if {[symbology::labwords::common $a] || ![symbology::labeffect::Read [Info $class $a] $now]} continue
            lappend top $a
            set unset [lsearch -all -inline -not -exact $unset $a]
        }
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
    set r $D.main.ask.rows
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
    set r $D.main.ask.rows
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
    variable unset
    set order {}
    foreach rank {0 1 2} {
        foreach a $unset {
            if {[symbology::labeffect::rank [EffectOf $a]] == $rank} {lappend order $a}
        }
    }
    set unset $order
    Arrange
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
            set with "no value for [Label $class $by]"
        } else {
            set another [expr {[symbology::labmodel::value [symbology::labmodel::get sel] $by] eq "" ? "" : "another "}]
            set with "$another[string tolower [Label $class $by] 0 0], such as [Said $class $by $value]"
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
                return "Only with [Label $class $pair]"
            }
            return "No visible effect found"
        }
        none {
            return "Not shown on the chart"
        }
    }
    return
}

# Writes the line of a row: 1 when the line came or went.
proc symbology::lab::Effect {class a} {
    variable D
    variable inputs
    set w $D.main.ask.rows.r_$a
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
        set items [Choices $info $same]
        if {[$w.in.v cget -values] ne $items} {$w.in.v configure -values $items}
    }
    expr {$was != ($text eq "")}
}

# The description of an input: its fault, or what its attribute does.
proc symbology::lab::Describe {a} {
    variable D
    variable inputs
    set w $D.main.ask.rows.r_$a
    set text [$w.fault cget -text]
    if {$text eq "" && [winfo exists $w.effect.text]} {set text [string trim [$w.effect.text cget -text]]}
    ztk::accessible [dict get $inputs $a] -description $text
}

# Switches between the paper chart symbols and the simplified symbols. The
# row then has no button, so the focus goes to its input.
proc symbology::lab::Switch {a} {
    variable inputs
    symbology::state::set mariner [With [symbology::state::get mariner] simplified_points [expr {![Simplified]}]]
    Tell "The chart now has [expr {[Simplified] ? "simplified" : "paper chart"}] symbols."
    FocusRow $a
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

# The size that shows the features well, in steps of 0.5: as large as the
# well permits for the arcs of a sectored light and for the text, and small
# for an area or a line. The numbers are px at the size 1.
proc symbology::lab::Fit {w h} {
    variable good
    if {[dict get [lindex [symbology::labmodel::features] 0] prim] ne "P"} {return [expr {min($w, $h) < 300 ? 1 : 2}]}
    set most 4
    set high 50
    foreach f [symbology::labmodel::features] {
        if {[dict exists $f first SECTR1]} {
            set most 3
            set high 98
        } elseif {[dict get $f class] eq "TOPMAR"} {
            # The topmark is above its buoy, 29 px from the middle.
            set high [expr {max($high, 60)}]
        }
    }
    # The text starts right of the symbol. The symbol is at one third of the
    # width (Middle).
    set wide 40
    foreach t [Items $good 1] {set wide [expr {max($wide, 26 + 7.8 * [string length [TextOf [lindex $t 1]]])}]}
    set size [expr {min($most, $w * 0.66 / $wide, double($h) / $high)}]
    return [expr {max(1, int($size * 2) / 2.0)}]
}

# The place in the middle of a picture that is WIDE chart px wide. The text
# of a symbol is on its right, so the symbol is left of the middle.
proc symbology::lab::Middle {wide} {
    variable zoom
    lassign [symbology::labmodel::place] lon lat
    if {[dict get [lindex [symbology::labmodel::features] 0] prim] ne "P"} {return [list $lon $lat]}
    return [list [expr {$lon + $wide / 6.0 * 360 / (512 * 2 ** $zoom)}] $lat]
}

# The picture of the engine for a well of W by H px: its two sides in chart
# px, and its pixel ratio. ztk draws a photo of up to 1,022 px on a side in
# full, so a larger well has a picture of 1,000 px that the canvas scales.
# The engine has a ratio of at most 12. Above the ratio 4, it leaves out large
# fill patterns.
proc symbology::lab::Sides {w h screen} {
    variable size
    variable widest
    set ratio [expr {min(12, $size * min($screen, double($widest) / max($w, $h)))}]
    foreach f [lrange [symbology::labmodel::features] 0 end-1] {
        if {[dict get $f prim] ne "P"} {set ratio [expr {min(4, $ratio)}]}
    }
    return [list [expr {int(ceil($w / $size))}] [expr {int(ceil($h / $size))}] $ratio]
}

# One step of the size.
proc symbology::lab::Resize {dir} {
    variable size
    variable sizes
    variable fit 0
    set size [expr {max([lindex $sizes 0], min([lindex $sizes 1], $size + $dir))}]
}

proc symbology::lab::Draw {} {
    variable D
    variable drawtimer
    variable ran
    variable drawn
    variable zoom
    variable zooms
    variable size
    variable sizes
    variable fit
    after cancel $drawtimer
    set drawtimer {}
    if {$ran eq "" || [symbology::state::get tab] ne "lab"} return
    set w [winfo width $D.main.pic.well]
    set h [winfo height $D.main.pic.well]
    if {$w < 20 || $h < 20} return
    if {$fit && [set to [Fit $w $h]] != $size} {
        set size $to
        after cancel $drawtimer
        set drawtimer {}
    }
    # A bad zoom keeps the last picture.
    if {![string is double -strict $zoom] || $zoom < [lindex $zooms 0] || $zoom > [lindex $zooms 1]} {
        return
    }
    $D.main.pic.well.size.now configure -text "[regsub {\.0$} $size {}]\u00d7"
    $D.main.pic.well.size.smaller state [expr {$size <= [lindex $sizes 0] ? "disabled" : "!disabled"}]
    $D.main.pic.well.size.larger state [expr {$size >= [lindex $sizes 1] ? "disabled" : "!disabled"}]
    lassign $ran spec mariner
    set screen [Ratio]
    set palette [symbology::state::get palette]
    # The selected feature gets the text of the picture. The marks and the
    # instructions keep the order of the model.
    if {$spec eq [symbology::labmodel::spec]} {
        set spec [symbology::labmodel::spec [symbology::labmodel::get sel]]
    }
    set key [list $spec $mariner $w $h $zoom $size $screen $palette]
    if {$key eq $drawn} return
    set sides [Sides [expr {$w - 2}] [expr {$h - 2}] $screen]
    lassign $sides wide high ratio
    if {[catch {
        Timed "portray png" engine::labPng $spec -size [list $wide $high] \
            -at [Middle [expr {double($w) / $size}]] -zoom $zoom -palette $palette -ratio $ratio -mariner $mariner
    } png]} {
        Note "No picture: $png" alert
        return
    }
    symbology::lab::photo configure -data $png
    ztk::draw clear symbology::lab::drawing
    ztk::draw image symbology::lab::drawing symbology::lab::photo 0 0 [expr {$wide * $size}] [expr {$high * $size}]
    set drawn $key
    variable shot [list [list {*}[lrange $key 1 end] [symbology::labmodel::get sel]] $png]
    Seen
}

# Corrects the sentence of the last edit with the two pictures.
proc symbology::lab::Seen {} {
    variable edit
    variable said
    variable shot
    variable baseshot
    variable faults
    if {$edit eq "" || [llength $faults] || [lindex $shot 0] ne [lindex $baseshot 0]} return
    set text [Say [expr {[lindex $shot 1] eq [lindex $baseshot 1]}]]
    if {$text eq $said} return
    set said $text
    if {$said ne ""} {Note $said}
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
    Tell [dict get {undo "The last change is undone." redo "The change is back."} $what]
    Restored
}

proc symbology::lab::Reset {} {
    if {![symbology::labmodel::reset]} return
    Tell "The picture is as it was at the start. Undo brings your changes back."
    Restored
}

proc symbology::lab::Restored {} {
    variable D
    set form [expr {[symbology::labmodel::get sel] ne $symbology::lab::current}]
    if {!$form && [symbology::labmodel::get sel] eq "below"} {set form 1}
    Refresh $form
    set keep $symbology::lab::said
    symbology::state::set ground [symbology::labmodel::get ground]
    Tell $keep
    Now
    if {[focus] eq "" || ![winfo viewable [focus]]} FocusPart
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
    set spec [Quiet $name symbology::labmodel::spec]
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
