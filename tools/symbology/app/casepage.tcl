# The Real charts page of the detail: the selected item on real NOAA charts.
#
#   symbology::casepage::mount FRAME   ;# makes the page in FRAME
#   symbology::casepage::step DIR      ;# the next (1) or the previous (-1) case
#   symbology::casepage::zoom Z        ;# 0, 1, or 2: 1, 2, or 4 times as large
#   symbology::casepage::mark 0|1      ;# the marker; saved
#   symbology::casepage::shown         ;# what the page shows, a dict
#
# FRAME has the calm line FRAME.empty of the shell. The page takes its place.
# The page has two forms. An item with cases has the picture, the marker on
# the place of the case, and the controls. An item with no case has the
# reason, and a button for each item with the same name that has a case.
# cases.tcl decides which form an item gets.
#
# The files come through app::read, below the folder of --cases: index.json
# at the first show of the page, and each archive at its first picture. The
# last archives stay open, up to the limit "keep". A change draws the
# picture one time, after the events of the change. A page that is not on
# the screen reads and draws nothing until its next show.
#
# The state key "case" has the case: chart, index (from 0), marker, and
# zoom. A new item starts at its first case. The zoom of an item is 1 when
# its symbol is smaller than 16 px on the chart, or when the page is large
# enough for nearly the whole case at 2 times. Else it is 0: a small page
# shows the largest part of the chart then. A zoom that the user picks stays
# for each item.
#
# The marker is a pair of canvas items over the picture: a light line below
# a dark one shows on each palette. The picture of the engine stays as it is.

namespace eval symbology::casepage {
    variable frame {}
    variable photo {}
    # The index is read: "" (not yet), ok, none (no cases folder), or bad.
    variable index {}
    variable fault {}
    # {NAME HANDLE} of the open archives, the last used one at the end.
    variable open {}
    variable keep 6
    # The zoom that the user picked, or "" for the zoom of the item.
    variable pick {}
    # The item of the last "state case": a new item starts at case 1.
    variable target {}
    variable last {state none}
    # {W H} of the well of the last picture.
    variable drawnsize {}
    # 1 while Case lays out the page.
    variable laying 0
    variable timer {}
    variable dirty 1
    # 1 when the next picture comes from a step: the screen reader says it.
    variable announce 0
    # The variables of the controls.
    variable zoomvar 0
    variable markvar 1
    # The bounds of each symbol in mm, and the largest scale at which the
    # engine draws each pattern.
    variable bounds {}
    variable limit {}
    # The ID of the stylesheet of the page.
    variable sheet {}
}

proc symbology::casepage::mount {f} {
    variable frame $f
    variable photo [image create photo]
    variable markvar
    variable sheet [ztk::style add [app::text cases.css]]

    set v $f.view
    frame $v -borderwidth 0
    ztk::class $v add cpage

    # An item inside a line style or a pattern: the text and the link.
    frame $v.inside -borderwidth 0
    ztk::class $v.inside add inside
    ttk::label $v.inside.text -text ""
    ttk::button $v.inside.go -text ""
    ztk::class $v.inside.go add go

    # The chart of the case.
    frame $v.head -borderwidth 0
    ztk::class $v.head add chead
    ttk::label $v.head.chart -text ""
    ztk::class $v.head.chart add chart
    ttk::label $v.head.place -text ""
    ztk::class $v.head.place add place

    frame $v.well -borderwidth 1 -relief solid
    ztk::class $v.well add cwell
    canvas $v.well.c -highlightthickness 0 -borderwidth 0 -width 200 -height 150 -takefocus 1
    ztk::class $v.well.c add cwell
    ztk::accessible $v.well.c -role image \
        -description "Left and Right show the other cases. Minus and Equals change the zoom."
    pack $v.well.c -fill both -expand 1

    frame $v.bar -borderwidth 0
    ztk::class $v.bar add cbar
    frame $v.bar.step -borderwidth 0
    ttk::button $v.bar.step.prev -text "Previous" -command {symbology::casepage::step -1}
    ttk::label $v.bar.step.count -text "" -anchor center -width 8
    ztk::class $v.bar.step.count add count
    ttk::button $v.bar.step.next -text "Next" -command {symbology::casepage::step 1}
    pack $v.bar.step.prev $v.bar.step.count $v.bar.step.next -side left
    frame $v.bar.zoom -borderwidth 0
    ztk::accessible $v.bar.zoom -role radiogroup -name "Zoom of the picture"
    ttk::label $v.bar.zoom.label -text "Zoom"
    pack $v.bar.zoom.label -side left -padx {0 6}
    foreach z {0 1 2} {
        set k [expr {1 << $z}]
        set b $v.bar.zoom.z$z
        ttk::radiobutton $b -text "${k}x" -style Toolbutton \
            -variable symbology::casepage::zoomvar -value $z \
            -command [list symbology::casepage::zoom $z]
        ztk::accessible $b -name "$k times"
        ztk::tooltip $b [lindex {
            "The size of the symbols on a chart"
            "Two times as large (= and - in the picture)"
            "Four times as large (= and - in the picture)"} $z]
        bind $b <Key-Left> {symbology::casepage::ZoomStep -1 1; break}
        bind $b <Key-Right> {symbology::casepage::ZoomStep 1 1; break}
        pack $b -side left
    }
    ttk::checkbutton $v.bar.mark -text "Show the marker" \
        -variable symbology::casepage::markvar \
        -command {symbology::casepage::mark $symbology::casepage::markvar}
    ztk::tooltip $v.bar.mark "The marker is on the position of the feature: a point, a middle point of a line, or the middle of the box of an area."

    ttk::label $v.facts -text "" -anchor w -justify left
    ztk::class $v.facts add cfacts
    ttk::label $v.night -anchor w -justify left \
        -text "Night and dusk charts are dark by S-52 design. The picture is true."
    ztk::class $v.night add cfacts

    # The form with no case.
    frame $v.none -borderwidth 0
    ztk::class $v.none add cnone
    ttk::label $v.none.title -text "" -justify center -anchor center
    ztk::class $v.none.title add title
    ttk::label $v.none.text -text "" -justify center -anchor center
    ztk::class $v.none.text add text
    frame $v.none.near -borderwidth 0
    ztk::class $v.none.near add near
    for {set i 0} {$i < 8} {incr i} {
        ttk::button $v.none.near.b$i -text ""
        ztk::class $v.none.near.b$i add go
    }

    foreach {key cmd} {
        Left {step -1} Right {step 1}
        minus {ZoomStep -1} KP_Subtract {ZoomStep -1}
        equal {ZoomStep 1} plus {ZoomStep 1} KP_Add {ZoomStep 1}
    } {
        bind $v.well.c <Key-$key> "symbology::casepage::$cmd; break"
    }
    bind $v.well.c <Button-1> {focus %W}
    bind $v.well.c <Configure> symbology::casepage::Resized
    bind $v <Configure> {symbology::casepage::Wrap %W %w}
    bind $v.none <Configure> {symbology::casepage::Wrap %W %w}
    bind $f <Map> symbology::casepage::Shown
    ztk::shortcut add case-prev bracketleft -label "Previous real chart case" \
        -command {symbology::casepage::Key -1}
    ztk::shortcut add case-next bracketright -label "Next real chart case" \
        -command {symbology::casepage::Key 1}

    set case [symbology::state::get case]
    dict set case marker [string is true -strict [app::prefs get case.marker 1]]
    symbology::state::set case $case
    set markvar [dict get $case marker]
    foreach key {tab item} {symbology::state::on $key symbology::casepage::ItemChanged}
    foreach key {palette scheme mariner} {symbology::state::on $key symbology::casepage::Changed}
    symbology::state::on case symbology::casepage::CaseChanged
    pack forget $f.empty
    pack $v -fill both -expand 1
    Schedule
}

# ---- the commands ----------------------------------------------------------------

proc symbology::casepage::step {dir} {
    variable last
    if {[dict get $last state] ne "cases"} return
    set n [dict get $last count]
    if {$n < 2} return
    set case [symbology::state::get case]
    dict set case index [expr {([dict get $case index] + $dir + $n) % $n}]
    symbology::state::set case $case
    Schedule 1
}

proc symbology::casepage::zoom {z} {
    variable pick
    if {$z ni {0 1 2}} {error "bad zoom \"$z\": must be 0, 1, or 2"}
    set pick $z
    set case [symbology::state::get case]
    dict set case zoom $z
    symbology::state::set case $case
}

proc symbology::casepage::mark {on} {
    set on [string is true -strict $on]
    app::prefs set case.marker $on
    set case [symbology::state::get case]
    dict set case marker $on
    symbology::state::set case $case
}

# The last picture or message: state (cases, or a state of "cases look", or
# nobuild, bad, none), kind, id, and, for a case, count, index, chart, lon,
# lat, variant, view (the dict of "cases view"), at (the zoom of the
# engine), and error ("" when the picture is there).
proc symbology::casepage::shown {} {
    variable last
    return $last
}

# ---- the keys --------------------------------------------------------------------

# The keys [ and ]: they work while the page shows.
proc symbology::casepage::Key {dir} {
    variable frame
    if {[winfo viewable $frame]} {step $dir}
}

# With FOCUS 1, the focus follows the button of the zoom.
proc symbology::casepage::ZoomStep {dir {focus 0}} {
    variable frame
    set z [expr {max(0, min(2, [dict get [symbology::state::get case] zoom] + $dir))}]
    zoom $z
    if {$focus} {focus $frame.view.bar.zoom.z$z}
}

# ---- the state -------------------------------------------------------------------

proc symbology::casepage::Target {} {
    set tab [symbology::state::get tab]
    return [list [lindex [dict get $symbology::shell::tabs $tab] 1] [symbology::state::get item]]
}

# A new item starts at its first case, also when the page does not show.
proc symbology::casepage::ItemChanged {key value} {
    variable target
    set new [Target]
    if {$new ne $target} {
        set target $new
        set case [symbology::state::get case]
        dict set case index 0
        dict set case chart {}
        symbology::state::set case $case
    }
    Schedule
}

proc symbology::casepage::CaseChanged {key case} {
    variable last
    # Sync writes the chart, the index, and the zoom that the page shows.
    if {[dict get $last state] eq "cases" && [dict get $case index] == [dict get $last index]
            && [dict get $case chart] eq [dict get $last chart]
            && [dict get $case zoom] == [dict get $last zoom]} {
        Marker
        return
    }
    Schedule
}

proc symbology::casepage::Changed {key value} Schedule

proc symbology::casepage::Schedule {{say 0}} {
    variable timer
    variable dirty 1
    variable announce
    if {$say} {set announce 1}
    if {$timer eq ""} {set timer [after 0 symbology::casepage::Tick]}
}

proc symbology::casepage::Tick {} {
    variable timer {}
    variable frame
    variable dirty
    if {!$dirty || ![winfo viewable $frame]} return
    set dirty 0
    Sync
}

proc symbology::casepage::Shown {} {
    variable dirty
    if {$dirty} Schedule
}

# A new size of the well: the old picture stays in the middle until the new
# one is there.
proc symbology::casepage::Resized {} {
    variable frame
    variable last
    variable drawnsize
    variable laying
    Place
    set w $frame.view.well.c
    if {!$laying && [dict get $last state] eq "cases"
            && $drawnsize ne [list [winfo width $w] [winfo height $w]]} Schedule
}

# ---- the files ---------------------------------------------------------------------

# Reads index.json and the manifest one time.
proc symbology::casepage::Load {} {
    variable index
    variable fault
    if {$index ne ""} return
    if {![dict get [app::config] cases]} {
        set index none
        return
    }
    if {[catch {app::json decode [app::read index.json]} list]} {
        set index bad
        set fault $list
        return
    }
    # The manifest gives the reasons and the scales. The page works without
    # it.
    if {[catch {app::json decode [app::read cases-manifest.json]} manifest]} {set manifest {}}
    if {[catch {symbology::cases read $list $manifest} msg]} {
        set index bad
        set fault $msg
        return
    }
    set index ok
}

# The handle of an archive. It opens at the first use.
proc symbology::casepage::Archive {name} {
    variable open
    variable keep
    set i [lsearch -exact -index 0 $open $name]
    if {$i >= 0} {
        set entry [lindex $open $i]
        set open [lreplace $open $i $i]
    } else {
        set entry [list $name [engine::chartopen [list -bytes [app::read $name]]]]
    }
    lappend open $entry
    while {[llength $open] > $keep} {
        engine::chartclose [lindex $open 0 1]
        set open [lrange $open 1 end]
    }
    return [lindex $entry 1]
}

# ---- the page ------------------------------------------------------------------------

# Shows the parts of the page in LIST only. A focus in a part that goes
# away moves to the tabs of the page.
proc symbology::casepage::Parts {list} {
    variable frame
    set focus [focus]
    foreach w [winfo children $frame.view] {
        set name [winfo name $w]
        set gone [expr {$name ni $list}]
        if {$gone && ($focus eq $w || [string match $w.* $focus])} {focus [winfo parent $frame]}
        ztk::class $w [expr {$gone ? "add" : "remove"}] gone
    }
}

# The page of the item in the state.
proc symbology::casepage::Sync {} {
    variable frame
    variable index
    variable fault
    variable last
    lassign [Target] kind id
    set tabs $symbology::shell::tabs
    set noun [lindex [dict get $tabs [symbology::state::get tab]] 2]
    if {$kind ni {symbol linestyle pattern}} {
        return [Message none $kind $id "Colours have no real chart case." \
            "Select a symbol, a line style, or a pattern to see it on NOAA charts."]
    }
    Load
    if {$index eq "none"} {
        return [Message nobuild $kind $id "No real chart cases in this build." \
            "Start the app with --cases DIR. DIR is the output folder of scripts/catalogue-cases.sh build."]
    }
    if {$index eq "bad"} {
        return [Message bad $kind $id "The cases folder has no good index.json." $fault]
    }
    if {$id eq ""} {
        return [Message none $kind $id "No $noun selected." \
            "Select a $noun to see it on real NOAA charts."]
    }
    set d [symbology::cases look $kind $id]
    set title "No NOAA chart of this build shows $id."
    # The charts of this page are a small set. The Where page knows them all.
    if {[dict get $d state] ne "cases" && [symbology::placepage::Load]
            && [set count [symbology::places count $kind $id]] ne ""} {
        lassign $count n
        return [Message elsewhere $kind $id $title \
            "[symbology::cases number $n] other NOAA [expr {$n == 1 ? "chart has" : "charts have"}] it. The page Where shows them."]
    }
    switch -- [dict get $d state] {
        cases {return [Case $kind $id $d]}
        variant {
            set near [dict get $d near]
            set text "$id draws for another setting or attribute value than the charts have."
            if {[llength $near]} {append text " These ${noun}s with the same name have cases:"}
            return [Message variant $kind $id $title $text $near]
        }
        display {
            return [Message display $kind $id "$id is not a feature of a chart." \
                "The chart display draws it itself, for example a scale bar, a cursor, or an update mark."]
        }
        absent {
            return [Message absent $kind $id $title \
                "No feature of the NOAA charts makes the S-101 rules draw it."]
        }
    }
    Message unknown $kind $id $title "The cases of this build do not give a reason."
}

# The form with no case.
proc symbology::casepage::Message {state kind id title text {near {}}} {
    variable frame
    variable last
    set last [dict create state $state kind $kind id $id title $title text $text near $near]
    set n $frame.view.none
    Parts none
    $n.title configure -text $title
    $n.text configure -text $text
    for {set i 0} {$i < 8} {incr i} {
        set b $n.near.b$i
        set other [lindex $near $i]
        ztk::class $b [expr {$other eq "" ? "add" : "remove"}] gone
        $b configure -text $other -command [list symbology::casepage::Go $kind $other]
        ztk::accessible $b -name "Show $other"
    }
    ztk::class $n.near [expr {[llength $near] ? "remove" : "add"}] gone
}

# Opens another item. The page stays.
proc symbology::casepage::Go {kind id} {
    dict for {tab spec} $symbology::shell::tabs {
        if {[lindex $spec 1] eq $kind} {
            symbology::state::set tab $tab
            symbology::state::set item $id
        }
    }
}

# The form with a case: D is the dict of "cases look".
proc symbology::casepage::Case {kind id d} {
    variable frame
    variable last
    variable pick
    variable zoomvar
    variable markvar
    variable announce
    variable laying
    set v $frame.view
    set cases [dict get $d cases]
    set n [llength $cases]
    set case [symbology::state::get case]
    set i [expr {max(0, min($n - 1, [dict get $case index]))}]
    set c [lindex $cases $i]
    # The line style or the pattern around the item, and the item that the
    # case shows.
    set in [expr {[dict exists $d in] ? [dict get $d in] : ""}]
    set drawn [expr {$in ne "" ? $in : [list $kind $id]}]
    # A zoom that another part of the app set is a pick too.
    if {[dict get $last state] eq "cases" && [dict get $case zoom] != [dict get $last zoom]} {
        set pick [dict get $case zoom]
    }
    set z [expr {$pick ne "" ? $pick : [Large] || ($in eq "" && [Small $kind $id])}]
    set chart [dict get $c chart]
    set last [dict create state cases kind $kind id $id count $n index $i zoom $z \
        chart $chart lon [dict get $c lon] lat [dict get $c lat] \
        variant [dict get $c variant] in $in view {} at {} error {}]
    dict set case index $i
    dict set case chart $chart
    dict set case zoom $z
    symbology::state::set case $case
    set zoomvar $z
    set markvar [dict get $case marker]
    set palette [symbology::state::get palette]

    set parts {head well bar facts}
    if {$in ne ""} {
        lappend parts inside
        lassign $drawn hkind holder
        set noun [dict get {linestyle {line style} pattern pattern} $hkind]
        $v.inside.text configure -text "$id is a part of the $noun $holder. The charts show $holder."
        $v.inside.go configure -text "Go to $holder" -command [list symbology::casepage::Go $hkind $holder]
    }
    if {$palette ne "day"} {lappend parts night}
    Parts $parts

    set scale ""
    set info [symbology::cases chart $chart]
    if {[dict exists $info scale]} {set scale [symbology::cases scale [dict get $info scale]]}
    set name [expr {$scale eq "" ? $chart : "$chart, scale $scale"}]
    $v.head.chart configure -text "NOAA chart $name"
    $v.head.place configure -text [symbology::cases place [dict get $c lon] [dict get $c lat]]
    $v.bar.step.count configure -text "[expr {$i + 1}] of $n"
    foreach w {prev next} {$v.bar.step.$w state [expr {$n < 2 ? "disabled" : "!disabled"}]}
    foreach k {0 1 2} {$v.bar.zoom.z$k configure -takefocus [expr {$k == $z}]}
    # The state of an old view can hide a focused button of the zoom.
    if {[string match $v.bar.zoom.z* [focus]]} {focus $v.bar.zoom.z$z}
    set facts "[dict get $c source]."
    set words [symbology::text variant [dict get $c variant]]
    if {$words ne ""} {append facts " The mariner setting is $words."}
    append facts " Each display category shows, also at a scale where a chart hides the feature."
    set settings [symbology::cases settings [lindex $drawn 1] [dict get $c variant] \
        $palette [symbology::state::get mariner]]
    if {[dict exists $settings safety_depth]} {
        append facts " The safety depth is [dict get $settings safety_depth] m."
    }
    if {[lindex $drawn 0] eq "linestyle"} {
        append facts " For an area, the marker is on the middle of the area. The line is its edge, which can be outside the picture."
    }
    $v.facts configure -text $facts
    ztk::accessible $v.well.c -name "$id on the NOAA chart $name, case [expr {$i + 1}] of $n, zoom [expr {1 << $z}]x, $palette palette"
    if {$announce} {
        ztk::announce "Case [expr {$i + 1}] of $n: $name."
        set announce 0
    }
    # The new texts can change the size of the well. The picture that comes
    # now has the new size, so Resized asks for no other one.
    set laying 1
    update idletasks
    set laying 0
    Draw $c $settings
}

# 1 when the page has room for nearly the whole case at 2 times.
proc symbology::casepage::Large {} {
    variable frame
    return [expr {[winfo width $frame.view] >= 940 && [winfo height $frame.view] >= 760}]
}

# 1 when the item draws smaller than 16 px on a chart, else 0.
proc symbology::casepage::Small {kind id} {
    if {$kind ne "symbol"} {return 0}
    lassign [Bounds $id] x0 y0 x1 y1
    return [expr {max($x1 - $x0, $y1 - $y0) * [PxPerMm] < 16}]
}

proc symbology::casepage::PxPerMm {} {
    return [dict get [engine::Catalogue] px_per_mm]
}

# The bounds of a symbol in mm about its pivot.
proc symbology::casepage::Bounds {id} {
    variable bounds
    if {$bounds eq ""} {
        foreach s [engine::list symbol] {
            if {[dict exists $s bounds]} {dict set bounds [dict get $s id] [dict get $s bounds]}
        }
    }
    if {[dict exists $bounds $id]} {return [dict get $bounds $id]}
    return {0 0 0 0}
}

# The largest scale at which the engine draws each pattern: it has a cap of
# 854 px on a side of the cell.
proc symbology::casepage::Limit {} {
    variable limit
    if {$limit eq ""} {
        set side 1
        foreach p [engine::list pattern] {
            foreach mm [dict get $p cell] {set side [expr {max($side, $mm * [PxPerMm])}]}
        }
        set limit [expr {854.0 / $side}]
    }
    return $limit
}

# ---- the picture -----------------------------------------------------------------------

# The picture of the case C, with the mariner settings SETTINGS.
proc symbology::casepage::Draw {c settings} {
    variable frame
    variable photo
    variable last
    variable drawnsize
    set w $frame.view.well.c
    set drawnsize [list [winfo width $w] [winfo height $w]]
    set view [symbology::cases view {*}$drawnsize \
        [dict get $last zoom] [Density] [Limit]]
    set d [dict get $view density]
    set full [lmap v [dict get $view size] {expr {$v * $d}}]
    set size [dict get $view pixels]
    set at [expr {[dict get $c zoom] + [dict get $view levels]}]
    dict set settings size_scale [dict get $view scale]
    dict set last view $view
    dict set last at $at
    if {[catch {
        set chart [Archive [dict get $c archive]]
        set t0 [clock microseconds]
        set picture [engine::chartpicture $chart [list [dict get $c lon] [dict get $c lat]] $at $size $settings]
        # The status bar has room for a short name of the call only.
        set symbology::shell::lastcall [list \
            [format "chart picture %s zoom %.4g" [dict get $c chart] $at] \
            [expr {([clock microseconds] - $t0) / 1000.0}]]
        symbology::shell::ShowCall
        if {$picture eq ""} {error "the engine gave no picture"}
        $photo configure -data $picture -density $d
        if {$size ne $full} {ztk::photo resize $photo $photo {*}$full}
    } msg]} {
        dict set last error $msg
        Fault "The picture of [dict get $c chart] failed: $msg"
        return
    }
    $w delete all
    $w create image 0 0 -image $photo -anchor nw -tags picture
    Marker
    Place
}

# The device px of the screen in one CSS px.
proc symbology::casepage::Density {} {
    set config [app::config]
    return [expr {[dict exists $config density] ? [dict get $config density] : 1}]
}

# A text in place of the picture. A screen reader says it.
proc symbology::casepage::Fault {text} {
    variable frame
    set w $frame.view.well.c
    $w delete all
    $w create text 0 0 -text $text -anchor center -justify center -tags message \
        -fill [dict get [symbology::theme colors [app::theme]] --fg]
    ztk::accessible $w -name $text
    ztk::announce $text
    Place
}

# The marker: a ring and four ticks about the place. The ring goes around
# the whole symbol, at each rotation.
proc symbology::casepage::Marker {} {
    variable frame
    variable last
    variable markvar
    set w $frame.view.well.c
    set markvar [dict get [symbology::state::get case] marker]
    $w delete marker
    if {!$markvar || ![llength [$w find withtag picture]]} return
    set r 12
    if {[dict get $last kind] eq "symbol" && [dict get $last in] eq ""} {
        lassign [Bounds [dict get $last id]] x0 y0 x1 y1
        set k [expr {[PxPerMm] * (1 << [dict get $last zoom])}]
        set far [expr {hypot(max(abs($x0), abs($x1)), max(abs($y0), abs($y1))) * $k}]
        set r [expr {round(max($r, min(120, $far + 5)))}]
    }
    foreach {tag colour width} {light #ffffff 3.5 dark #1a1915 1.5} {
        $w create oval -$r -$r $r $r -outline $colour -width $width -fill {} \
            -tags [list marker ring $tag]
        foreach {dx dy} {1 0 -1 0 0 1 0 -1} {
            $w create line [expr {$dx * $r}] [expr {$dy * $r}] \
                [expr {$dx * ($r + 8)}] [expr {$dy * ($r + 8)}] \
                -fill $colour -width $width -tags [list marker tick $tag]
        }
    }
    Place
}

# The picture in the middle of the well, and the marker on the middle of the
# picture: the engine puts the place of the case there.
proc symbology::casepage::Place {} {
    variable frame
    variable photo
    set w $frame.view.well.c
    set W [winfo width $w]
    set H [winfo height $w]
    set cx [expr {$W / 2}]
    set cy [expr {$H / 2}]
    if {[llength [$w find withtag picture]]} {
        # The size of a photo is in CSS px, with the density applied.
        $w coords picture [expr {$cx - [image width $photo] / 2}] \
            [expr {$cy - [image height $photo] / 2}]
    }
    if {[llength [$w find withtag marker]]} {
        lassign [Middle $w] mx my
        $w move marker [expr {$cx - $mx}] [expr {$cy - $my}]
    }
    $w itemconfigure message -width [expr {max(60, $W - 40)}]
    $w coords message $cx $cy
}

# The middle of the ring.
proc symbology::casepage::Middle {w} {
    lassign [$w coords [lindex [$w find withtag ring] 0]] x0 y0 x1 y1
    return [list [expr {($x0 + $x1) / 2.0}] [expr {($y0 + $y1) / 2.0}]]
}

proc symbology::casepage::Wrap {w width} {
    if {[winfo name $w] eq "none"} {
        foreach l {title text} {$w.$l configure -wraplength [expr {max(120, min(520, $width - 48))}]}
        return
    }
    foreach l {facts night} {$w.$l configure -wraplength [expr {max(120, $width - 32)}]}
}
