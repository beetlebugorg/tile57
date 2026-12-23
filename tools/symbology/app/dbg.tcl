# The debug panels of the symbology app: the drawer (F8) at the bottom of
# the detail pane. A page of the app gives a portrayal, and the panels show
# how the rules made it.
#
#   dbg::mount FRAME                  ;# the drawer of the panels; call it once
#   dbg::show RESULT ?-rerun CMD?     ;# shows a portrayal in the current mode tab
#   dbg::clear                        ;# the current mode tab has no portrayal
#   dbg::feature ID                   ;# the feature of the result that the panels show
#   dbg::select N                     ;# selects instruction N in each panel, from 1
#   dbg::page NAME                    ;# opens the drawer at one panel
#   dbg::log LEVEL TEXT               ;# adds a line to the log: info, warning, or error
#
# RESULT is the dict of tile57::portray feature or of $c portray INDEX. The
# drawer keeps one result for each mode tab. A second `show` in the same tab
# compares each feature with the same feature of the result before it, and
# marks the rows that changed. The same result again, with the same CMD and
# the same settings, keeps the marks.
#
# CMD gives the result again for other mariner settings: it runs as CMD
# MARINER TRACE. For the feature editor that is
# [list engine::dbgPortray $json]. With it, a change in the Mariner panel
# shows the new result at once, and the panel can tell which settings change
# the drawing. The panel writes the state key "mariner", a dict of the
# settings that are not at their default. A page that draws a picture
# listens to that key.
#
# The panels:
#
#   instructions  one row for each drawing, or the raw text of the rules
#   trace         the rule, its calls, the reads, and the instructions
#   mariner       the settings, with their effect on this drawing
#   timings       the steps of this portrayal and the last engine calls,
#                 without the calls that the panels make for themselves
#   log           the errors of the app, the engine, and the rules
#
# One instruction is the selection. The rows, the raw text, and the trace
# show the same selection. The line under the panels says which rule drew it
# and what the rule read.
#
# The first time that the drawer opens, the panels get their widgets. A
# picture of the grid costs more with each widget in the window, so a closed
# drawer has none.
#
# dbgmodel.tcl makes the data of the panels from the result. The colours of
# the tags come from theme.tcl, because a tag of a treeview has no CSS.

namespace eval dbg {
    # The frame of the drawer, or "" before `mount`.
    variable F {}
    # 1 when the drawer has its widgets.
    variable built 0
    # The id of the stylesheet dbg.css.
    variable sheet {}
    # Mode tab -> dict of result, rerun, feature, mariner, and marks
    # (feature ID -> the list of dbg::model diff).
    variable views {}
    variable pages {
        instructions Instructions trace {Rule trace} mariner Mariner
        timings Timings log Log
    }
    variable page instructions
    # The panels that do not show the current data yet.
    variable stale {}
    # The number of the selected instruction, or "".
    variable cur {}
    # The mode tab and the feature of the data on the screen.
    variable subject {}
    # The rows and the steps of the feature on the screen.
    variable rows {}
    variable steps {}
    # 1: the raw text is in place of the rows.
    variable raw 0
    # 1: the trace shows the reads that found no value.
    variable unset 0
    # The share of the drawer of the detail pane.
    variable split 0.4
    # The setting in the editor of the Mariner panel, and its value.
    variable setting {}
    variable value {}
    # Setting -> 1 when it changes the drawing, else 0.
    variable effects {}
    # The log: {TIME LEVEL TEXT}. The time counts from the start of the app.
    variable lines {}
    variable started [clock milliseconds]
    # The count of the entries of symbology::errors in the log.
    variable seen 0
    # Key -> the small picture of a row.
    variable pics
    array set pics {}
    variable maxlog 500
    # Catalogue tab -> dict of the IDs that it has.
    variable known
    array set known {}
}

# ---- the window ------------------------------------------------------------------

proc dbg::mount {frame} {
    variable F
    set F $frame
    bind $F <Map> {if {"%W" eq $dbg::F} dbg::Build}
    # The last engine call in the status bar opens the timings. A key binding
    # makes a widget a tab stop, so the key needs a label that is one.
    bind .status.call <ButtonRelease-1> {+dbg::page timings}
    if {[.status.call cget -takefocus] eq "1"} {bind .status.call <Key-Return> {+dbg::page timings}}
    symbology::state::on tab dbg::ModeChanged
    symbology::state::on palette dbg::PaletteChanged
    symbology::state::on scheme dbg::SchemeChanged
    symbology::state::on mariner dbg::MarinerChanged
    trace add variable ::symbology::errors write dbg::ErrorsChanged
    if {[llength [info procs ::symbology::keys::group]]} {
        symbology::keys::group "Debug panels" {
            {Enter {Open the item in the catalogue, or go from the trace to the instruction}}
            {Shift+Enter {Go from an instruction to the rule trace, and back}}
            {{Left, Right} {Change the selected mariner setting}}
            {Ctrl+C {Copy the panel as text}}
        }
    }
    ErrorsChanged
    if {[winfo ismapped $F]} Build
}

# Makes the widgets of the panels.
proc dbg::Build {} {
    variable F
    variable built
    variable sheet
    variable pages
    variable split
    if {$built} return
    set built 1
    foreach w [winfo children $F] {destroy $w}
    ztk::class $F add dbg
    set sheet [ztk::style add [app::text dbg.css]]

    set saved [app::prefs get layout.drawer $split]
    if {![string is double -strict $saved] || $saved <= 0 || $saved >= 1} {set saved $split}
    symbology::splitter::create $F.split -container [winfo parent $F] -after $F \
        -orient vertical -min-before 160 -min-after 150 -ratio $saved -default $split \
        -name "Resize the debug panels" -label "the debug panels" \
        -apply dbg::Height -command {app::prefs set layout.drawer}
    pack $F.split -side top -fill x

    # The tab list and the feature are one row. The bodies are frames below
    # it.
    frame $F.bar -borderwidth 0
    ztk::class $F.bar add dbg
    ttk::notebook $F.bar.tabs -takefocus 1
    ztk::class $F.bar.tabs add dbgtabs
    ztk::accessible $F.bar.tabs -name "Debug panels"
    dict for {name label} $pages {
        frame $F.bar.tabs.$name -height 0 -width 0 -borderwidth 0
        $F.bar.tabs add $F.bar.tabs.$name -text $label
    }
    ttk::combobox $F.bar.feature -state readonly -width 30 -takefocus 1
    ztk::accessible $F.bar.feature -name "Feature"
    pack $F.bar.tabs -side left
    pack $F.bar.feature -side right
    pack $F.bar -side top -fill x -padx 8

    # Two lines of text: the height stays, so the panel over it does not
    # move with the selection.
    frame $F.why -borderwidth 0 -height 38
    pack propagate $F.why 0
    ztk::class $F.why add dbg
    ttk::label $F.why.text -text "" -anchor nw -justify left
    ztk::class $F.why.text add dbgwhy
    ztk::accessible $F.why.text -role status
    pack $F.why.text -fill both -expand 1
    pack $F.why -side bottom -fill x -padx 10 -pady {4 6}
    bind $F.why <Configure> [list apply {{label w} {
        $label configure -wraplength [expr {max(100, $w - 8)}]
    }} $F.why.text %w]

    dict for {name label} $pages {
        frame $F.$name -borderwidth 0
        ztk::class $F.$name add dbg
        ztk::accessible $F.$name -name $label -role region
    }
    Instructions $F.instructions
    Trace $F.trace
    MarinerPanel $F.mariner
    Timings $F.timings
    Log $F.log

    bind $F.bar.tabs <<NotebookTabChanged>> dbg::TabPicked
    bind $F.bar.feature <<ComboboxSelected>> dbg::FeaturePicked
    Tags
    Body
    Stale log
    Fresh
    # The detail pane has its size already, so the splitter sets the height
    # of the drawer now.
    symbology::splitter::ratio $F.split $saved
}

# The height of the drawer for PX of the detail pane. The drawer has its
# splitter at the top, and a margin of 12 px below.
proc dbg::Height {px} {
    variable F
    set h [expr {$px + [winfo reqheight $F.split] - 12}]
    if {[$F cget -height] != $h} {$F configure -height $h}
}

proc dbg::Button {path text command {tip {}}} {
    ttk::button $path -text $text -command $command
    if {$tip ne ""} {ztk::tooltip $path $tip}
    return $path
}

# A treeview with a scroll bar in FRAME.
proc dbg::Tree {frame name args} {
    set t $frame.tree
    ttk::treeview $t -selectmode browse -yscrollcommand [list $frame.scroll set] {*}$args
    ztk::class $t add dbg
    ztk::accessible $t -name $name
    ttk::scrollbar $frame.scroll -orient vertical -takefocus 0 -command [list $t yview]
    bind $t <Control-Key-c> {dbg::Copy; break}
    if {[tk windowingsystem] eq "aqua"} {bind $t <Command-Key-c> {dbg::Copy; break}}
    pack $frame.scroll -side right -fill y -padx {0 6} -pady {2 0}
    pack $t -side left -fill both -expand 1 -padx {8 2} -pady {2 0}
    return $t
}

proc dbg::Bar {f} {
    frame $f.bar -borderwidth 0
    ztk::class $f.bar add dbg
    pack $f.bar -side top -fill x -padx 8 -pady {2 2}
    return $f.bar
}

proc dbg::Column {t col text width args} {
    $t heading $col -text $text -anchor w
    $t column $col -width $width -minwidth 30 -stretch 0 -anchor w {*}$args
}

# The colours of the tags for the light or the dark scheme.
proc dbg::Tags {} {
    variable F
    set c [symbology::theme colors [app::theme]]
    foreach p {instructions trace mariner timings} {
        set t $F.$p.tree
        $t tag configure muted -foreground [dict get $c --muted]
        $t tag configure warn -foreground [dict get $c --warn]
        $t tag configure strong -font TkHeadingFont
        $t tag configure mark -background [dict get $c --accent-soft]
        $t tag configure flash -background [dict get $c --warn-soft]
    }
    $F.instructions.raw tag configure key -foreground [dict get $c --accent]
    $F.instructions.raw tag configure number -foreground [dict get $c --muted]
    $F.instructions.raw tag configure current -background [dict get $c --accent-soft]
    $F.log.text tag configure error -foreground [dict get $c --warn]
    $F.log.text tag configure warning -foreground [dict get $c --warn]
    $F.log.text tag configure time -foreground [dict get $c --muted]
}

# ---- the commands ----------------------------------------------------------------

proc dbg::Mode {} {return [symbology::state::get tab]}

# The view of the current mode tab, or "".
proc dbg::View {} {
    variable views
    set m [Mode]
    if {[dict exists $views $m]} {return [dict get $views $m]}
    return {}
}

proc dbg::show {result args} {
    variable views
    set rerun {}
    foreach {k v} $args {
        if {$k ne "-rerun"} {error "bad option \"$k\": must be -rerun"}
        set rerun $v
    }
    foreach k {features timings} {
        if {![dict exists $result $k]} {error "the result has no key \"$k\""}
    }
    set old [View]
    set features [dict get $result features]
    set mariner [Mariner]
    set ids [lmap f $features {dict get $f id}]
    set marks {}
    set feature [lindex $ids 0]
    if {$old ne ""} {
        if {[dict get $old feature] in $ids} {set feature [dict get $old feature]}
        set before {}
        foreach f [dict get $old result features] {dict set before [dict get $f id] $f}
        if {[Plain $features] eq [Plain [dict get $old result features]]
                && $mariner eq [dict get $old mariner] && $rerun eq [dict get $old rerun]} {
            set marks [dict get $old marks]
        } else {
            foreach f $features {
                set id [dict get $f id]
                if {![dict exists $before $id]} continue
                dict set marks $id [dbg::model diff \
                    [dbg::model rows [dict get $before $id] [dict get $old mariner]] \
                    [dbg::model rows $f $mariner]]
            }
        }
    }
    dict set views [Mode] [dict create result $result rerun $rerun feature $feature \
        mariner $mariner marks $marks]
    foreach f $features {
        foreach e [dict get $f trace] {
            if {[dict get $e event] eq "err"} {
                log error "[dict get $f class] [dict get $f id]: [dict get $e message]"
            }
        }
    }
    Fresh
    Flash
    return
}

# The features with no trace, to compare two results: a page can give the
# same portrayal with the trace and without it.
proc dbg::Plain {features} {
    return [lmap f $features {list [dict get $f id] [dict get $f class] [dict get $f raw]}]
}

proc dbg::clear {} {
    variable views
    dict unset views [Mode]
    Fresh
}

proc dbg::feature {id} {
    variable views
    set v [View]
    if {$v eq ""} {error "no portrayal in this tab"}
    set ids [lmap f [dict get $v result features] {dict get $f id}]
    if {$id ni $ids} {error "no feature \"$id\": must be [join $ids {, }]"}
    if {[dict get $v feature] eq $id} return
    dict set views [Mode] feature $id
    Fresh
}

# The dict of the feature on the screen, or "".
proc dbg::Feature {} {
    set v [View]
    if {$v eq ""} {return {}}
    foreach f [dict get $v result features] {
        if {[dict get $f id] eq [dict get $v feature]} {return $f}
    }
    return {}
}

proc dbg::page {name} {
    variable F
    variable pages
    if {![dict exists $pages $name]} {
        error "bad panel \"$name\": must be [join [dict keys $pages] {, }]"
    }
    dict set symbology::shell::drawer [Mode] 1
    symbology::shell::ShowDrawer
    Build
    $F.bar.tabs select $F.bar.tabs.$name
    TabPicked
}

proc dbg::log {level text} {
    variable lines
    variable maxlog
    variable started
    if {$level ni {info warning error}} {
        error "bad level \"$level\": must be info, warning, or error"
    }
    # The same line again does not repeat in the log.
    if {[lrange [lindex $lines end] 1 2] eq [list $level $text]} return
    lappend lines [list [format "%.1f s" [expr {([clock milliseconds] - $started) / 1000.0}]] $level $text]
    set lines [lrange $lines end-[expr {$maxlog - 1}] end]
    Stale log
    Show
}

# ---- the listeners -----------------------------------------------------------------

proc dbg::Shown {} {
    variable F
    variable built
    return [expr {$built && [winfo exists $F]}]
}

proc dbg::TabPicked {} {
    variable F
    variable page
    set name [winfo name [$F.bar.tabs select]]
    if {$name eq $page} return
    set page $name
    if {$name eq "timings"} {Stale timings}
    Body
    Show
}

# Packs the panel of the current tab.
proc dbg::Body {} {
    variable F
    variable pages
    variable page
    foreach name [dict keys $pages] {
        if {$name ne $page} {pack forget $F.$name}
    }
    # After the line at the bottom, which keeps its height in a low drawer.
    pack $F.$page -side top -fill both -expand 1 -after $F.why
}

proc dbg::FeaturePicked {} {
    variable F
    set v [View]
    set i [$F.bar.feature current]
    if {$v eq "" || $i < 0} return
    feature [dict get [lindex [dict get $v result features] $i] id]
}

proc dbg::ModeChanged {args} {
    set v [View]
    if {$v ne "" && [dict get $v mariner] ne [Mariner]} Rerun
    Fresh
}

proc dbg::PaletteChanged {args} {
    Stale instructions trace
    Show
}

proc dbg::SchemeChanged {args} {
    variable pics
    if {![Shown]} return
    foreach k [array names pics] {image delete $pics($k)}
    array unset pics
    Tags
    Stale instructions trace
    Show
}

# The background errors of the app go into the log.
proc dbg::ErrorsChanged {args} {
    variable seen
    set n [llength $::symbology::errors]
    foreach text [lrange $::symbology::errors $seen end] {log error $text}
    set seen $n
}

# ---- the work ------------------------------------------------------------------------

proc dbg::Stale {args} {
    variable stale
    foreach name $args {
        if {$name ni $stale} {lappend stale $name}
    }
}

# New data: the model of the feature, and each panel is stale.
proc dbg::Fresh {} {
    variable F
    variable rows
    variable steps
    variable cur
    variable effects
    variable subject
    if {![Shown]} return
    set f [Feature]
    # The same drawing stays selected in a new result of the same feature.
    set at 0
    foreach row $rows {
        if {[dict get $row n] eq $cur || $cur in [dict get $row setup]} break
        incr at
    }
    set new [list [Mode] [expr {$f eq "" ? "" : [dict get $f id]}]]
    if {$new ne $subject} {
        set subject $new
        set at 0
        $F.instructions.tree delete [$F.instructions.tree children {}]
    }
    set rows {}
    set steps {}
    if {$f ne ""} {
        set rows [dbg::model rows $f [dict get [View] mariner]]
        set steps [dbg::model steps $f]
    }
    set effects {}
    set cur {}
    if {[llength $rows]} {set cur [dict get [lindex $rows [expr {min($at, [llength $rows] - 1)}]] n]}
    Features
    Stale instructions trace mariner timings
    Show
    Why
}

# The list of the features, and the count of the changes on the tab.
proc dbg::Features {} {
    variable F
    set v [View]
    foreach w [list $F.bar.feature $F.instructions.bar $F.trace.bar] {
        ztk::class $w [expr {$v eq "" ? "add" : "remove"}] gone
    }
    if {$v eq ""} {
        $F.bar.feature configure -values {}
        $F.bar.feature set ""
        $F.bar.feature state disabled
        $F.bar.tabs tab $F.bar.tabs.instructions -text Instructions
        return
    }
    set names [lmap f [dict get $v result features] {Name $f}]
    set ids [lmap f [dict get $v result features] {dict get $f id}]
    $F.bar.feature state !disabled
    $F.bar.feature configure -values $names
    $F.bar.feature current [lsearch -exact $ids [dict get $v feature]]
    set n [llength [Marked]]
    $F.bar.tabs tab $F.bar.tabs.instructions \
        -text [expr {$n ? "Instructions ($n changed)" : "Instructions"}]
}

# "BOYLAT b7, LateralBuoy"
proc dbg::Name {f} {
    set out "[dict get $f class] [dict get $f id]"
    set class [dict get $f s101 class]
    if {$class ne ""} {append out ", $class"}
    return $out
}

# The entries of the marks of the feature that are not "same".
proc dbg::Marked {} {
    set v [View]
    if {$v eq "" || ![dict exists $v marks [dict get $v feature]]} {return {}}
    return [lmap m [dict get $v marks [dict get $v feature]] {
        if {[lindex $m 0] eq "same"} continue
        set m
    }]
}

# Draws the panel on the screen, if it is stale.
proc dbg::Show {} {
    variable F
    variable page
    variable stale
    if {![Shown]} return
    set i [lsearch -exact $stale $page]
    if {$i < 0} return
    set stale [lreplace $stale $i $i]
    switch -- $page {
        instructions ShowInstructions
        trace ShowTrace
        mariner ShowMariner
        timings ShowTimings
        log ShowLog
    }
}

proc dbg::Empty {t text} {
    $t configure -emptytext $text
}

proc dbg::Missing {} {
    if {[Mode] in {lab inspector}} {
        return "Select a feature to see how the rules draw it."
    }
    return "Edit a feature in the Lab, or pick one in the Inspector, to see how the rules draw it."
}

# ---- the selection -------------------------------------------------------------------

proc dbg::select {n} {
    variable cur
    set f [Feature]
    if {$n ne "" && ($f eq "" || ![string is integer -strict $n] || $n < 1
            || $n > [llength [dict get $f instructions]])} {
        error "no instruction \"$n\""
    }
    if {$n eq $cur} return
    set cur $n
    Mark
    Why
}

# Shows the selection in the rows, in the raw text, and in the trace. With
# FOLLOW 0, the trace does not scroll to it.
proc dbg::Mark {{follow 1}} {
    variable F
    variable cur
    if {![Shown]} return
    set t $F.instructions.tree
    set id [RowOf $cur]
    if {$id ne "" && [$t exists $id]} {
        if {[$t parent $id] ne ""} {$t item [$t parent $id] -open 1}
        Pick $t $id
    }
    set text $F.instructions.raw
    $text tag remove current 1.0 end
    if {$cur ne ""} {
        $text tag add current $cur.0 [expr {$cur + 1}].0
        $text mark set insert $cur.0
        $text see $cur.0
    }
    set t $F.trace.tree
    set id [StepOf $cur]
    if {$id ne "" && [$t exists $id]} {
        $t item [$t parent $id] -open 1
        Pick $t $id $follow
    }
}

proc dbg::Pick {t id {see 1}} {
    if {[$t selection] ne [list $id]} {$t selection set [list $id]}
    if {[$t focus] ne $id} {$t focus $id}
    if {$see} {$t see $id}
}

# The tree item of instruction N: a drawing, or an instruction that sets the
# state of one.
proc dbg::RowOf {n} {
    variable F
    if {$n eq ""} {return {}}
    foreach id [list r$n i$n] {
        if {[$F.instructions.tree exists $id]} {return $id}
    }
    return {}
}

proc dbg::StepOf {n} {
    variable steps
    if {$n eq ""} {return {}}
    foreach s $steps {
        if {[dict get $s n] eq $n} {return [dict get $s id]}
    }
    return {}
}

# The line under the panels.
proc dbg::Why {} {
    variable F
    variable cur
    variable rows
    variable steps
    if {![Shown]} return
    set f [Feature]
    if {$f eq ""} {
        Say ""
        return
    }
    if {$cur eq ""} {
        set text [dbg::model norule $f]
        if {$text eq ""} {set text "The rules give no drawing for [Name $f]."}
        Say $text
        return
    }
    set pair [lindex [dict get $f instructions] [expr {$cur - 1}]]
    set text "#$cur [join $pair :]"
    set e [dbg::model explain $f $steps $cur]
    if {$e eq ""} {
        append text ". There is no rule trace for this feature."
    } else {
        append text ". Rule [dict get $e rule] ([dict get $e source])"
        if {[llength [dict get $e calls]]} {append text ", with [join [dict get $e calls] {, }]"}
        append text "."
        set reads {}
        dict for {code list} [dict get $e reads] {lappend reads "$code = [join $list {, }]"}
        set more [expr {[llength $reads] - 8}]
        if {$more > 0} {set reads [concat [lrange $reads 0 7] [list "and $more more"]]}
        if {[llength $reads]} {append text " Attributes read: [join $reads {; }]."}
    }
    if {[lindex $pair 0] eq "TextInstruction"} {
        set tag [lindex [dbg::model untag [lindex $pair 1]] 1]
        if {$tag ne ""} {append text " The rule writes “$tag” before the name, and the chart shows the name only."}
    }
    foreach row $rows {
        if {[dict get $row n] eq $cur && [dict get $row hidden] ne ""} {
            set text "[dict get $row hidden] $text"
        }
    }
    foreach m [Marked] {
        lassign $m state change row
        if {$state ne "removed" && [dict get $row n] eq $cur} {
            set text "[expr {$state eq {new} ? {New} : "Changed: $change"}]. $text"
        }
    }
    Say $text
}

proc dbg::Say {text} {
    variable F
    $F.why.text configure -text $text
    ztk::tooltip $F.why.text $text
}

# ---- the panel Instructions ----------------------------------------------------------

proc dbg::Instructions {f} {
    set b [Bar $f]
    ttk::checkbutton $b.raw -text "Raw text" -variable dbg::raw -command dbg::RawChanged
    Button $b.open "Open item" dbg::OpenItem "Shows the item in its catalogue tab (Enter)"
    Button $b.trace "To trace" dbg::ToTrace "Goes to the rule trace (Shift+Enter)"
    Button $b.copy "Copy" dbg::Copy "Copies the rows as text (Ctrl+C)"
    ttk::label $b.count -text ""
    ztk::class $b.count add dbgcount
    pack $b.raw $b.open $b.trace $b.copy -side left -padx {0 6}
    pack $b.count -side right
    set t [Tree $f "Instructions" -columns {n kind color vg category priority plane notes}]
    # The text of a label is long: the column takes half of the free room.
    Column $t #0 Draws 190 -stretch 1
    Column $t n # 30
    Column $t kind Kind 76
    Column $t color Colour 64
    Column $t vg Group 84
    Column $t category Category 72
    Column $t priority Prio 42
    Column $t plane Radar 52
    Column $t notes Notes 140 -stretch 1
    bind $t <Configure> {dbg::Fold %W %w}
    text $f.raw -wrap none -height 4 -font TkFixedFont -state disabled -borderwidth 1 \
        -yscrollcommand [list $f.rscroll set]
    ztk::accessible $f.raw -name "Raw text of the instructions"
    ttk::scrollbar $f.rscroll -orient vertical -takefocus 0 -command [list $f.raw yview]
    bind $t <<TreeviewSelect>> dbg::RowPicked
    bind $t <Key-Return> {dbg::OpenItem; break}
    bind $t <Shift-Key-Return> {dbg::ToTrace; break}
    bind $t <Double-ButtonPress-1> {dbg::RowDouble %x %y}
    foreach {key dir} {Up -1 Down 1} {bind $f.raw <Key-$key> "[list dbg::RawStep $dir]; break"}
    bind $f.raw <Shift-Key-Return> {dbg::ToTrace; break}
    bind $f.raw <Key-Return> {dbg::OpenItem; break}
    bind $f.raw <ButtonRelease-1> {dbg::RawClick %x %y}
}

# In a narrow drawer, the columns with the least news go away, so that the
# notes keep their place.
proc dbg::Fold {t width} {
    set columns [$t cget -columns]
    set need [$t column #0 -width]
    foreach c $columns {incr need [expr {$c eq "notes" ? 140 : [$t column $c -width]}]}
    foreach c {plane category priority kind} {
        if {$need <= $width} break
        incr need -[$t column $c -width]
        set columns [lsearch -all -inline -not -exact $columns $c]
    }
    if {[$t cget -displaycolumns] ne $columns} {$t configure -displaycolumns $columns}
}

proc dbg::RawChanged {} {
    variable F
    variable raw
    set f $F.instructions
    foreach w [list $f.tree $f.scroll $f.raw $f.rscroll] {pack forget $w}
    if {$raw} {
        pack $f.rscroll -side right -fill y -padx {0 6} -pady {2 0}
        pack $f.raw -side left -fill both -expand 1 -padx {8 2} -pady {2 0}
    } else {
        pack $f.scroll -side right -fill y -padx {0 6} -pady {2 0}
        pack $f.tree -side left -fill both -expand 1 -padx {8 2} -pady {2 0}
    }
    update idletasks
    Mark
}

proc dbg::ShowInstructions {} {
    variable F
    variable rows
    variable steps
    set f $F.instructions
    set t $f.tree
    # The setup rows that are open stay open.
    set open {}
    foreach id [$t children {}] {
        if {[$t item $id -open]} {lappend open $id}
    }
    $t delete [$t children {}]
    set feature [Feature]
    $f.raw configure -state normal
    $f.raw delete 1.0 end
    if {$feature eq ""} {
        Empty $t [Missing]
        $f.raw configure -state disabled
        $f.bar.count configure -text ""
        return
    }
    set none [dbg::model norule $feature]
    Empty $t [expr {$none eq "" ? "The rules give no instruction for this feature." : $none}]
    set all [dict get $feature instructions]
    set v [View]
    if {[dict exists $v marks [dict get $v feature]]} {
        set list [dict get $v marks [dict get $v feature]]
    } else {
        set list [lmap row $rows {list same {} $row}]
    }
    set gone 0
    foreach m $list {
        lassign $m state text row
        set tags {}
        set notes [dict get $row notes]
        if {[dict get $row hidden] ne ""} {
            set notes [linsert $notes 0 [string trimright [dict get $row hidden] .]]
            lappend tags muted
        }
        if {![Known $row]} {
            set notes [linsert $notes 0 "not in the catalogue"]
            lappend tags warn
        }
        switch -- $state {
            changed {set notes [linsert $notes 0 "● $text"]; lappend tags mark}
            new {set notes [linsert $notes 0 "● new"]; lappend tags mark}
            removed {set notes [linsert $notes 0 "● removed"]; lappend tags muted}
        }
        set n [dict get $row n]
        set id [expr {$state eq "removed" ? "x[incr gone]" : "r$n"}]
        set what [dict get $row what]
        if {[dict get $row kind] eq "text"} {set what "“$what”"}
        $t insert {} end -id $id -text $what -image [Picture $row] -tags $tags \
            -open [expr {$id in $open}] -values [list \
                [expr {$state eq "removed" ? "" : $n}] [dict get $row label] [dict get $row color] \
                [dict get $row vg] [dict get $row category] [dict get $row priority] \
                [dict get $row plane] [join $notes "; "]]
        if {$state eq "removed"} continue
        foreach i [dict get $row setup] {SetupRow $t $id $i $all}
    }
    set rest [dbg::model rest $feature]
    if {[llength $rest]} {
        $t insert {} end -id rest -text "After the last drawing" -tags muted -open [expr {"rest" in $open}]
        foreach i $rest {SetupRow $t rest $i $all}
    }
    set i 0
    foreach pair $all {
        incr i
        lassign $pair key value
        if {$i > 1} {$f.raw insert end \n}
        $f.raw insert end [format "%3d  " $i] number $key key ":$value"
    }
    $f.raw configure -state disabled
    set hidden [llength [lsearch -all -not -exact [lmap row $rows {dict get $row hidden}] {}]]
    set text [Count [llength $rows] drawing]
    if {$hidden} {append text ", $hidden hidden"}
    append text [expr {$hidden ? ", [llength $all] in all" : ", [Count [llength $all] instruction]"}]
    $f.bar.count configure -text $text
    Mark 0
}

proc dbg::Count {n noun} {
    return "$n $noun[expr {$n == 1 ? {} : {s}}]"
}

proc dbg::SetupRow {t parent i all} {
    lassign [lindex $all [expr {$i - 1}]] key value
    $t insert $parent end -id i$i -text $key -tags muted -values [list $i sets {} {} {} {} {} $value]
}

# The small picture of a row: the item on the ground of the chart, or a
# swatch of the colour. "" when the engine draws none.
proc dbg::Picture {row} {
    variable pics
    set kind [dict get $row kind]
    set palette [symbology::state::get palette]
    set id [dict get $row item]
    if {$kind in {fill text} || ($kind eq "line" && [dict get $row tab] eq "colours")} {set kind color}
    set key "$kind,$id,$palette"
    if {[info exists pics($key)]} {return $pics($key)}
    if {$id eq ""} {return {}}
    set img [image create photo -width 56 -height 36 -density 2]
    if {$kind eq "color"} {
        set hex [Hex $id $palette]
        if {$hex eq ""} {
            image delete $img
            return {}
        }
        set dark [expr {[app::theme] eq "dark"}]
        $img put [dict get [symbology::theme colors [app::theme]] --line-strong] -to 6 2 50 34
        $img put [Blend $hex [expr {$dark ? 255 : 0}]] -to 8 4 48 32
        $img put $hex -to 10 6 46 30
    } else {
        set kind [dict get {symbol symbol pattern pattern line linestyle} $kind]
        lassign [Fit $kind $id] scale dx dy
        # The canvas has the 28 x 18 px about the middle of the drawing.
        set w [expr {28 + 2 * int(ceil(abs($dx)))}]
        set h [expr {18 + 2 * int(ceil(abs($dy)))}]
        if {[catch {engine::dbgQuiet engine::png $kind $id -size [list $w $h] -scale $scale -ratio 2 -palette $palette} png]
                || $png eq ""} {
            image delete $img
            return {}
        }
        set all [image create photo -density 2 -data $png]
        set x [expr {round($w + 2 * $dx - 28)}]
        set y [expr {round($h + 2 * $dy - 18)}]
        ztk::photo crop $all $img $x $y [expr {$x + 56}] [expr {$y + 36}]
        image delete $all
    }
    set pics($key) $img
    return $img
}

# The scale that puts a symbol in 24 x 15 px, and the offset in px of the
# middle of the drawing from the middle of the canvas: {SCALE DX DY}. The
# engine puts the middle of the drawing and the pivot together in the
# middle. A line style and a pattern have scale 1.
proc dbg::Fit {kind id} {
    if {$kind ne "symbol"} {return {1 0 0}}
    foreach d [engine::list symbol] {
        if {[dict get $d id] ne $id || ![dict exists $d bounds]} continue
        lassign [dict get $d bounds] x0 y0 x1 y1
        set ppm [engine::dbgPxPerMm]
        set s [expr {min(3.0, 24 / ($ppm * max($x1 - $x0, 0.1)), 15 / ($ppm * max($y1 - $y0, 0.1)))}]
        set k [expr {$ppm * $s}]
        return [list $s \
            [expr {(($x0 + $x1) - (min($x0, 0) + max($x1, 0))) / 2.0 * $k}] \
            [expr {(($y0 + $y1) - (min($y0, 0) + max($y1, 0))) / 2.0 * $k}]]
    }
    return {1 0 0}
}

# 1 when the catalogue has the item of the row, or when the row has no item.
proc dbg::Known {row} {
    variable known
    set tab [dict get $row tab]
    if {$tab eq ""} {return 1}
    if {![info exists known($tab)]} {
        set kind [dict get {symbols symbol lines linestyle patterns pattern colours color} $tab]
        set known($tab) {}
        foreach d [engine::list $kind] {dict set known($tab) [dict get $d id] 1}
    }
    return [dict exists $known($tab) [dict get $row item]]
}

proc dbg::Hex {token palette} {
    foreach c [engine::list color] {
        if {[dict get $c id] eq $token} {return [dict get $c $palette]}
    }
    return {}
}

# HEX with a quarter of black (0) or white (255).
proc dbg::Blend {hex to} {
    scan $hex #%2x%2x%2x r g b
    set out #
    foreach v [list $r $g $b] {append out [format %02x [expr {round($v * 0.75 + $to * 0.25)}]]}
    return $out
}

proc dbg::RowPicked {} {
    variable F
    set id [lindex [$F.instructions.tree selection] 0]
    if {[regexp {^[ri](\d+)$} $id -> n]} {select $n}
}

proc dbg::RowDouble {x y} {
    variable F
    set id [$F.instructions.tree identify row $x $y]
    if {[string match r* $id] && $id ne "rest"} OpenItem
}

proc dbg::RawStep {dir} {
    variable cur
    set f [Feature]
    if {$f eq "" || $cur eq ""} return
    set n [expr {max(1, min($cur + $dir, [llength [dict get $f instructions]]))}]
    select $n
    lassign [lindex [dict get $f instructions] [expr {$n - 1}]] key value
    ztk::announce "$n, $key $value"
}

proc dbg::RawClick {x y} {
    variable F
    if {[Feature] eq ""} return
    catch {select [lindex [split [$F.instructions.raw index @$x,$y] .] 0]}
}

# The row of the selection: its own, or the drawing that it sets up.
proc dbg::Current {} {
    variable rows
    variable cur
    foreach row $rows {
        if {[dict get $row n] eq $cur || $cur in [dict get $row setup]} {return $row}
    }
    return {}
}

# Goes to the item of the row in its catalogue tab.
proc dbg::OpenItem {} {
    set row [Current]
    if {$row eq "" || [dict get $row tab] eq ""} return
    symbology::state::set tab [dict get $row tab]
    symbology::state::set item [dict get $row item]
    symbology::state::set status "Opened [dict get $row item] from the debug panels."
}

proc dbg::ToTrace {} {
    variable F
    if {[Feature] eq ""} return
    page trace
    # The panel needs its height to scroll to the step.
    update idletasks
    Mark
    focus $F.trace.tree
}

proc dbg::ToRow {} {
    variable F
    variable raw
    if {[Feature] eq ""} return
    page instructions
    update idletasks
    Mark
    focus [expr {$raw ? "$F.instructions.raw" : "$F.instructions.tree"}]
}

# The marks of the change flash one time. With less motion, only the mark
# shows.
proc dbg::Flash {} {
    variable F
    after cancel dbg::Calm
    if {![Shown]} return
    if {[catch {dict get [ztk::style system] motion} motion]} {set motion no-preference}
    if {![llength [Marked]] || $motion eq "reduce"} return
    set t $F.instructions.tree
    foreach id [$t tag has mark] {$t tag add flash $id}
    after 600 dbg::Calm
}

proc dbg::Calm {} {
    variable F
    if {[Shown]} {$F.instructions.tree tag remove flash}
}

# ---- the panel Rule trace --------------------------------------------------------------

proc dbg::Trace {f} {
    set b [Bar $f]
    ttk::checkbutton $b.unset -text "Reads with no value" -variable dbg::unset \
        -command {dbg::Stale trace; dbg::Show}
    Button $b.row "To instruction" dbg::ToRow "Goes to the instruction (Enter)"
    Button $b.copy "Copy" dbg::Copy "Copies the trace as text (Ctrl+C)"
    ttk::label $b.count -text ""
    ztk::class $b.count add dbgcount
    pack $b.unset $b.row $b.copy -side left -padx {0 6}
    pack $b.count -side right
    set t [Tree $f "Rule trace" -columns {value n source}]
    Column $t #0 Step 300 -stretch 1
    Column $t value Value 100
    Column $t n # 40
    Column $t source Source 150
    bind $t <<TreeviewSelect>> dbg::StepPicked
    bind $t <Key-Return> {dbg::StepOpen; break}
    bind $t <Shift-Key-Return> {dbg::ToRow; break}
    bind $t <Double-ButtonPress-1> {dbg::StepDouble %x %y}
}

proc dbg::ShowTrace {} {
    variable F
    variable rows
    variable steps
    variable unset
    set f $F.trace
    set t $f.tree
    $t delete [$t children {}]
    $f.bar.count configure -text ""
    set feature [Feature]
    if {$feature eq ""} {
        Empty $t [Missing]
        return
    }
    if {![llength $steps]} {
        set none [dbg::model norule $feature]
        Empty $t [expr {$none eq "" ? "This portrayal has no rule trace." : $none}]
        return
    }
    set calls 0
    set reads 0
    set without 0
    set rules 0
    foreach s $steps {
        set kind [dict get $s kind]
        set text [dict get $s text]
        set value [dict get $s value]
        set tags {}
        switch -- $kind {
            rule {set text "Rule $text"; lappend tags strong}
            call {set text "Calls $text"; incr calls; lappend tags strong}
            attr {
                incr reads
                if {![dict get $s found]} {
                    incr without
                    if {!$unset} continue
                    set value "no value"
                    lappend tags muted
                }
                set text "Reads $text"
                if {[dict get $s count] > 1} {append text " ([dict get $s count] times)"}
            }
            err {set text "Error: $text"; lappend tags warn}
            emit {lappend tags strong}
        }
        set picture {}
        if {$kind eq "instruction"} {
            foreach row $rows {
                if {[dict get $row n] eq [dict get $s n]} {set picture [Picture $row]}
            }
            if {$picture eq ""} {lappend tags muted}
        }
        $t insert [dict get $s parent] end -id [dict get $s id] -text $text -open 1 -tags $tags \
            -image $picture -values [list $value [expr {[dict get $s n] eq "" ? "" : "#[dict get $s n]"}] [dict get $s source]]
    }
    $f.bar.count configure -text \
        "[Count $calls call], [Count $reads read], $without with no value"
    # A new trace starts at its rule.
    Mark 0
}

proc dbg::Step {} {
    variable F
    variable steps
    set id [lindex [$F.trace.tree selection] 0]
    foreach s $steps {
        if {[dict get $s id] eq $id} {return $s}
    }
    return {}
}

proc dbg::StepPicked {} {
    set s [Step]
    if {$s ne "" && [dict get $s n] ne ""} {select [dict get $s n]}
}

# Enter: an instruction goes to its row. Another step opens or closes.
proc dbg::StepOpen {} {
    variable F
    set s [Step]
    if {$s eq ""} return
    if {[dict get $s n] ne ""} {
        ToRow
    } else {
        set id [dict get $s id]
        $F.trace.tree item $id -open [expr {![$F.trace.tree item $id -open]}]
    }
}

proc dbg::StepDouble {x y} {
    variable F
    set s [Step]
    if {$s ne "" && [$F.trace.tree identify row $x $y] eq [dict get $s id] && [dict get $s n] ne ""} ToRow
}

# ---- the panel Mariner -------------------------------------------------------------------

# The settings now: the defaults with the changes of the state.
proc dbg::Mariner {} {
    return [dict merge [engine::dbgMariner] [symbology::state::get mariner]]
}

proc dbg::MarinerPanel {f} {
    set b [Bar $f]
    ttk::label $b.name -text "" -width 20
    frame $b.box -borderwidth 0
    ztk::class $b.box add dbg
    Button $b.reset "Default" {dbg::Reset one} "Puts this setting back to its default"
    Button $b.all "All defaults" {dbg::Reset all} "Puts each setting back to its default"
    ttk::label $b.count -text ""
    ztk::class $b.count add dbgcount
    pack $b.name $b.box $b.reset $b.all -side left -padx {0 6}
    pack $b.count -side right
    set t [Tree $f "Mariner settings" -columns {value default effect}]
    Column $t #0 Setting 200
    Column $t value Value 90
    Column $t default Default 90
    Column $t effect "Effect on this drawing" 200 -stretch 1
    foreach s [dbg::model settings] {
        $t insert {} end -id [dict get $s key] -text [dict get $s label]
    }
    bind $t <<TreeviewSelect>> dbg::SettingPicked
    bind $t <Key-Left> {dbg::Nudge -1; break}
    bind $t <Key-Right> {dbg::Nudge 1; break}
    bind $t <Key-space> {dbg::Nudge 1; break}
    bind $t <Key-Return> {dbg::Edit; break}
    $t selection set safety_contour
    $t focus safety_contour
}

proc dbg::Setting {key} {
    foreach s [dbg::model settings] {
        if {[dict get $s key] eq $key} {return $s}
    }
    error "no setting \"$key\""
}

# A value for a person: "10 m", "on", "symbolized".
proc dbg::Words {s v} {
    switch -- [dict get $s type] {
        flag {return [expr {$v ? "on" : "off"}]}
        number {return "[dbg::model::Num $v] [dict get $s unit]"}
        text {return [expr {$v eq "" ? "the chart" : $v}]}
    }
    return $v
}

proc dbg::ShowMariner {} {
    variable F
    set t $F.mariner.tree
    set now [Mariner]
    set default [engine::dbgMariner]
    set changed 0
    foreach s [dbg::model settings] {
        set key [dict get $s key]
        if {![dict exists $now $key]} {
            $t detach [list $key]
            continue
        }
        set v [dict get $now $key]
        set d [dict get $default $key]
        set text [Words $s $v]
        set tags {}
        if {$v != $d} {
            append text "  ●"
            incr changed
            lappend tags mark
        }
        $t item $key -tags $tags
        $t set $key value $text
        $t set $key default [Words $s $d]
        $t set $key effect {}
    }
    $F.mariner.bar.count configure -text [expr {$changed ? "$changed changed" : ""}]
    $F.mariner.bar.all state [expr {$changed ? "!disabled" : "disabled"}]
    SettingPicked
    after cancel dbg::Probe
    after idle dbg::Probe
}

# Runs the portrayal again with each setting changed, a few settings in each
# step, and compares the rows. So the panel says which settings have an
# effect. A flag gets its other value. A depth gets 0 m and 1000 m. The
# steps stop when another panel shows. The rows do not show soundings, so
# the effect on them is not known.
proc dbg::Probe {} {
    variable F
    variable page
    variable effects
    variable rows
    if {![Shown] || $page ne "mariner"} return
    set v [View]
    set t $F.mariner.tree
    if {$v eq "" || [dict get $v rerun] eq "" || [dbg::model direct [Feature]]} {
        foreach s [dbg::model settings] {
            if {[$t exists [dict get $s key]]} {
                $t set [dict get $s key] effect [expr {$v eq "" ? "" : "not known for this portrayal"}]
            }
        }
        return
    }
    set now [Mariner]
    set t0 [clock milliseconds]
    foreach s [dbg::model settings] {
        set key [dict get $s key]
        if {![dict exists $now $key] || [dict get $s type] eq "text"} continue
        if {![dict exists $effects $key]} {
            if {[clock milliseconds] - $t0 > 20} {
                after 1 dbg::Probe
                return
            }
            set old [dict get $now $key]
            switch -- [dict get $s type] {
                flag {set others [list [expr {!$old}]]}
                number {set others {0 1000}}
                choice {set others [lsearch -all -inline -not -exact [dict get $s values] $old]}
            }
            set hit 0
            foreach other $others {
                set m $now
                dict set m $key $other
                if {[catch {engine::dbgQuiet {*}[dict get $v rerun] [Changes $m] 0} r]} {
                    log error "the portrayal with $key $other failed: $r"
                    return
                }
                foreach f [dict get $r features] {
                    if {[dict get $f id] ne [dict get $v feature]} continue
                    foreach d [dbg::model diff $rows [dbg::model rows $f $m]] {
                        if {[lindex $d 0] ne "same"} {set hit 1}
                    }
                }
                if {$hit} break
            }
            dict set effects $key $hit
        }
        $t set $key effect [expr {[dict get $effects $key] ? "changes it" : "no effect"}]
        $t tag remove muted $key
        if {![dict get $effects $key]} {$t tag add muted $key}
    }
}

# The settings of M that are not at their default.
proc dbg::Changes {m} {
    set out {}
    set default [engine::dbgMariner]
    dict for {k v} $m {
        if {[dict exists $default $k] && $v != [dict get $default $k]} {dict set out $k $v}
    }
    return $out
}

# Makes the control of the selected setting.
proc dbg::SettingPicked {} {
    variable F
    variable setting
    variable value
    set t $F.mariner.tree
    set key [lindex [$t selection] 0]
    if {$key eq ""} return
    set s [Setting $key]
    set b $F.mariner.bar
    set v [dict get [Mariner] $key]
    if {[dict get $s type] eq "number"} {set v [dbg::model::Num $v]}
    set value $v
    if {$key ne $setting || ![winfo exists $b.box.w]} {
        destroy $b.box.w
        set setting $key
        $b.name configure -text [dict get $s label]
        switch -- [dict get $s type] {
            flag {ttk::checkbutton $b.box.w -text "On" -variable dbg::value -command dbg::Apply}
            number {
                ttk::spinbox $b.box.w -from 0 -to 1000 -increment 1 -width 8 \
                    -textvariable dbg::value -command dbg::Apply
            }
            choice {
                ttk::combobox $b.box.w -state readonly -width 12 -values [dict get $s values] \
                    -textvariable dbg::value
                bind $b.box.w <<ComboboxSelected>> dbg::Apply
            }
            text {ttk::entry $b.box.w -width 8 -textvariable dbg::value}
        }
        if {[dict get $s type] in {number text}} {
            bind $b.box.w <Key-Return> {dbg::Apply; break}
            bind $b.box.w <FocusOut> dbg::Apply
        }
        ztk::accessible $b.box.w -name [dict get $s label]
        pack $b.box.w -side left
    }
    $b.reset state [expr {$v != [dict get [engine::dbgMariner] $key] ? "!disabled" : "disabled"}]
}

proc dbg::Edit {} {
    variable F
    set w $F.mariner.bar.box.w
    if {![winfo exists $w]} return
    focus $w
    catch {$w selection range 0 end}
}

# The value of the control goes to the settings. A bad number goes back.
proc dbg::Apply {} {
    variable setting
    variable value
    if {$setting eq ""} return
    set s [Setting $setting]
    if {[dict get $s type] eq "number" && (![string is double -strict $value] || $value < 0)} {
        symbology::state::set status "[dict get $s label] must be a number of metres, 0 or more."
        SettingPicked
        return
    }
    Change $setting $value
}

# One step of the selected setting: 1 m, or the next value.
proc dbg::Nudge {dir} {
    variable setting
    if {$setting eq ""} return
    set s [Setting $setting]
    set v [dict get [Mariner] $setting]
    switch -- [dict get $s type] {
        flag {set v [expr {!$v}]}
        number {set v [expr {max(0, $v + $dir)}]}
        choice {
            set list [dict get $s values]
            set v [lindex $list [expr {([lsearch -exact $list $v] + $dir) % [llength $list]}]]
        }
        text {return [Edit]}
    }
    Change $setting $v
    ztk::announce "[dict get $s label] [Words $s $v]"
}

proc dbg::Change {key v} {
    set m [Mariner]
    if {[dict get [Setting $key] type] eq "number"} {set v [dbg::model::Num $v]}
    dict set m $key $v
    symbology::state::set mariner [Changes $m]
}

proc dbg::Reset {what} {
    variable setting
    if {$what eq "all"} {
        symbology::state::set mariner {}
    } elseif {$setting ne ""} {
        Change $setting [dict get [engine::dbgMariner] $setting]
    }
}

# A change of the settings, from this panel or from another part of the app.
proc dbg::MarinerChanged {args} {
    Stale mariner
    Rerun
    Show
}

# The portrayal again, with the settings now.
proc dbg::Rerun {} {
    set v [View]
    if {$v eq "" || [dict get $v rerun] eq ""} return
    set cmd [dict get $v rerun]
    if {[catch {{*}$cmd [symbology::state::get mariner] 1} result]} {
        log error $result
        symbology::state::set status "The portrayal failed: $result"
        return
    }
    show $result -rerun $cmd
    Summary
}

# The status text after a change: what changed in the drawing.
proc dbg::Summary {} {
    if {[dbg::model direct [Feature]]} {
        symbology::state::set status \
            "tile57 draws the soundings directly, so the panels do not show their changes."
        return
    }
    set out {}
    foreach m [Marked] {
        lassign $m state text row
        set name [string tolower [dict get $row label]]
        # The text of a change can have the item already: "DEPMS → DEPMD".
        if {[string first [dict get $row what] $text] < 0} {append name " [dict get $row what]"}
        lappend out "$name [expr {$state eq {changed} ? $text : $state}]"
    }
    symbology::state::set status [expr {[llength $out]
        ? "The drawing changed: [join $out {; }]." : "The drawing did not change."}]
}

# ---- the panel Timings --------------------------------------------------------------------

proc dbg::Timings {f} {
    set b [Bar $f]
    Button $b.again "Refresh" {dbg::Stale timings; dbg::Show} "Reads the last calls again"
    Button $b.clear "Clear" dbg::ClearTimings "Forgets the calls"
    Button $b.copy "Copy" dbg::Copy "Copies the times as text (Ctrl+C)"
    ttk::label $b.count -text ""
    ztk::class $b.count add dbgcount
    pack $b.again $b.clear $b.copy -side left -padx {0 6}
    pack $b.count -side right
    set t [Tree $f "Timings" -columns {ms p95 max bytes}]
    Column $t #0 Call 280 -stretch 1
    Column $t ms "Time, ms" 90 -anchor e
    Column $t p95 "95 %, ms" 90 -anchor e
    Column $t max "Longest, ms" 100 -anchor e
    Column $t bytes Bytes 90 -anchor e
    foreach c {ms p95 max bytes} {$t heading $c -anchor e}
}

proc dbg::Ms {v} {return [format %.2f $v]}

proc dbg::ShowTimings {} {
    variable F
    set f $F.timings
    set t $f.tree
    set open {}
    foreach id [$t children {}] {if {[$t item $id -open]} {lappend open $id}}
    $t delete [$t children {}]
    set v [View]
    if {$v ne ""} {
        set times [dict get $v result timings]
        $t insert {} end -id now -text "This portrayal" -open 1 -tags strong \
            -values [list [Ms [dict get $times total_ms]]]
        foreach {k name} {write_ms "Write the chart" parse_ms "Read the chart"
                adapt_ms "S-57 to S-101" rules_ms "Run the rules"} {
            if {[dict exists $times $k]} {
                $t insert now end -text $name -values [list [Ms [dict get $times $k]]]
            }
        }
    }
    if {[catch {engine::dbgStats} calls]} {
        log error $calls
        set calls {}
    }
    foreach g [dbg::model times $calls] {
        set cmd [dict get $g cmd]
        set id "g $cmd"
        set text "$cmd, [Count [dict get $g n] call]"
        if {[dict get $g failed]} {append text ", [dict get $g failed] failed"}
        $t insert {} end -id $id -text $text -open [expr {$id in $open}] -tags strong \
            -values [list [Ms [dict get $g p50]] [Ms [dict get $g p95]] [Ms [dict get $g max]]]
        foreach c [lreverse $calls] {
            if {[dict get $c cmd] ne $cmd} continue
            set ok [dict get $c ok]
            $t insert $id end -text [expr {$ok ? $cmd : "$cmd, failed"}] -tags [expr {$ok ? "" : "warn"}] \
                -values [list [Ms [dict get $c ms]] {} {} [expr {[dict get $c bytes] ? [dict get $c bytes] : ""}]]
        }
    }
    Empty $t "No engine call yet."
    $f.bar.count configure -text "The last [Count [llength $calls] call]. A group shows the median time."
}

proc dbg::ClearTimings {} {
    engine::dbgStats 1
    Stale timings
    Show
}

# ---- the panel Log ------------------------------------------------------------------------

proc dbg::Log {f} {
    set b [Bar $f]
    Button $b.copy "Copy" dbg::Copy "Copies the log (Ctrl+C)"
    Button $b.clear "Clear" {set dbg::lines {}; dbg::Stale log; dbg::Show} "Empties the log"
    ttk::label $b.count -text ""
    ztk::class $b.count add dbgcount
    pack $b.copy $b.clear -side left -padx {0 6}
    pack $b.count -side right
    text $f.text -wrap word -height 4 -font TkFixedFont -state disabled -borderwidth 1 \
        -takefocus 1 -yscrollcommand [list $f.scroll set]
    ztk::accessible $f.text -name "Log" -role log
    ttk::scrollbar $f.scroll -orient vertical -takefocus 0 -command [list $f.text yview]
    pack $f.scroll -side right -fill y -padx {0 6} -pady {2 0}
    pack $f.text -side left -fill both -expand 1 -padx {8 2} -pady {2 0}
}

proc dbg::ShowLog {} {
    variable F
    variable lines
    set w $F.log.text
    $w configure -state normal
    $w delete 1.0 end
    foreach line $lines {
        lassign $line time level text
        if {[$w index end-1c] ne "1.0"} {$w insert end \n}
        $w insert end [format "%9s  " $time] time [format "%-8s" $level] $level $text
    }
    if {![llength $lines]} {$w insert end "No error and no warning." time}
    $w configure -state disabled
    $w see end
    set n [llength [lsearch -all -index 1 -exact $lines error]]
    $F.log.bar.count configure -text "[Count [llength $lines] line], [Count $n error]"
}

# ---- copy ------------------------------------------------------------------------------------

# The panel on the screen as text: the columns with tabs between them, and
# two spaces for each level of a tree.
proc dbg::Copy {} {
    variable F
    variable page
    variable raw
    variable lines
    if {$page eq "log"} {
        set out [join [lmap l $lines {join $l \t}] \n]
    } elseif {$page eq "instructions" && $raw} {
        set out [expr {[Feature] eq "" ? "" : [join [split [string trimright [dict get [Feature] raw] ";"] ";"] \n]}]
    } else {
        set t $F.$page.tree
        set head [list [$t heading #0 -text]]
        foreach c [$t cget -columns] {lappend head [$t heading $c -text]}
        set out [join [concat [list [join $head \t]] [Lines $t {} 0]] \n]
    }
    clipboard clear
    clipboard append -- $out
    symbology::state::set status "Copied [Count [llength [split $out \n]] line]."
    return $out
}

proc dbg::Lines {t parent level} {
    set out {}
    foreach id [$t children $parent] {
        lappend out [string trimright \
            "[string repeat {  } $level][$t item $id -text]\t[join [$t item $id -values] \t]" \t]
        lappend out {*}[Lines $t $id [expr {$level + 1}]]
    }
    return $out
}
