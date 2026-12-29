# The Inspector: a live chart that a person can move, and the features at
# a place on it.
#
#   symbology::inspector::mount            ;# makes the parts; main.tcl calls it once
#   symbology::inspector::go LON LAT ZOOM  ;# moves the view
#   symbology::inspector::zoom STEP        ;# zooms about the middle of the chart
#   symbology::inspector::whole            ;# shows all of the chart
#   symbology::inspector::pick LON LAT     ;# the features at a place
#   symbology::inspector::add NAME BYTES   ;# opens a chart of the user
#   symbology::inspector::has NAME         ;# 1 when the app can open the NOAA chart
#   symbology::inspector::arrive NAME PLACE ID ;# opens it at a place, and picks the feature that draws ID
#   symbology::inspector::shown            ;# what the Inspector shows, a dict
#
# The browse pane has the list of the charts, the features at the picked
# place, and the attributes of the selected feature. The detail pane has
# the chart, and the debug panels below it show how the rules draw the
# selected feature (dbg.tcl).
#
# The charts are source charts (S-57), because an archive has no feature
# for the rules. charts.json of the cases folder names the ones of this
# build. The sample chart of the repository is there in each build. The
# user can add a .000 or a .pmtiles file. A chart that the Where page opens
# comes from the folder of --enc, or from the one for the charts of NOAA. A
# chart of a folder opens with the updates beside it, and a chart that the
# user adds opens alone.
#
# The state key "item" is the name of the chart, and the key "place" is the
# view. A change of the view on the screen goes to the state when the
# picture is there.
#
# The picture of the engine is larger than the canvas by a margin on each
# side. A drag or a zoom moves and scales the last picture at once (the
# view of the canvas). The engine draws the new view when the input rests
# for 90 ms. The origin of the canvas is the middle of the last picture.

namespace eval symbology::inspector {
    variable B .body.browse.insp
    variable F .body.detail.insp
    variable C .body.detail.insp.well.c
    # The charts of the list, and "" before the first read. The charts of
    # the user have the key bytes.
    variable charts {}
    # The open chart: name, handle, kind, bytes, and geometry (index -> the
    # GeoJSON geometry). "" when none is open.
    variable chart {}
    variable photo {}
    variable margin 48
    # The view, and the view of the last picture.
    variable view {}
    variable base {}
    # The size of the canvas at the last picture.
    variable drawn {}
    # The features at the picked place, the place, and the selected row.
    variable picks {}
    variable picked {}
    # The chart and the catalogue item of "arrive", {NAME ID}, until its place
    # is on the screen. A chart that does not open clears it.
    variable target {}
    variable current -1
    # 0: the Inspector opens and draws no chart, for a test of the panels.
    variable live 1
    variable timer {}
    variable dirty 1
    variable reading 0
    # The place that the state and the view last had in common. The state gets
    # the place of a move only when its picture is drawn.
    variable placed {}
    # The time of the last picture in ms (Move).
    variable cost 0
    # The drag: the start of the pointer, and 1 after it moved.
    variable drag {}
    variable moved 0
    variable pinch 0
    variable narrow 0
    variable fault {}
    variable chartvar {}
    # The text of the status bar before the Inspector wrote there, and the
    # last text of the Inspector.
    variable before {}
    variable said {}
}

proc symbology::inspector::mount {} {
    variable B
    variable F
    variable C
    variable photo [image create photo]
    ztk::style add [app::text inspector.css]

    # ---- the browse pane ----
    frame $B -borderwidth 0
    ztk::class $B add insp
    ttk::label $B.title -text "NOAA charts"
    ztk::class $B.title add ihead
    ztk::class $B.title add icharts
    ttk::treeview $B.charts -show {} -columns {place scale} -selectmode browse -height 4 -takefocus 1
    ztk::class $B.charts add sidebar
    ztk::accessible $B.charts -name "Charts"
    $B.charts column place -width 200 -stretch 1
    $B.charts column scale -width 84 -stretch 0 -anchor e
    frame $B.at -borderwidth 0
    ttk::label $B.at.title -text "At this place"
    ztk::class $B.at.title add ihead
    ttk::label $B.at.place -text ""
    ztk::class $B.at.place add iplace
    pack $B.at.title -side left
    pack $B.at.place -side right
    frame $B.picks -borderwidth 0
    ttk::treeview $B.picks.tree -show {} -columns {name class} -selectmode browse -height 3 -takefocus 1 \
        -emptytext "Click the chart to see what is there." -yscrollcommand [list $B.picks.y set]
    ztk::accessible $B.picks.tree -name "Features at this place"
    $B.picks.tree column name -width 190 -stretch 1
    $B.picks.tree column class -width 80 -stretch 0
    ttk::scrollbar $B.picks.y -orient vertical -takefocus 0 -command [list $B.picks.tree yview]
    ttk::label $B.name -text "" -anchor w -justify left
    ztk::class $B.name add ihead
    ttk::label $B.class -text "" -anchor w -justify left
    ztk::class $B.class add iplace
    frame $B.attrs -borderwidth 0
    ttk::treeview $B.attrs.tree -show {} -columns {name value} -selectmode browse -height 3 -takefocus 1 \
        -yscrollcommand [list $B.attrs.y set]
    ztk::accessible $B.attrs.tree -name "Attributes of the feature"
    $B.attrs.tree column name -width 140 -stretch 0
    $B.attrs.tree column value -width 140 -stretch 1
    ttk::scrollbar $B.attrs.y -orient vertical -takefocus 0 -command [list $B.attrs.tree yview]
    ztk::class $B.picks add ilist
    ztk::class $B.attrs add ilist
    ztk::class $B.attrs add iattrs
    foreach part {picks attrs} {
        pack $B.$part.y -side right -fill y
        pack $B.$part.tree -side left -fill both -expand 1
    }
    foreach e {<Key-Return> <Control-Key-c> <Command-Key-c>} {
        catch {bind $B.attrs.tree $e {symbology::inspector::CopyValue; break}}
    }

    # ---- the detail pane ----
    frame $F -borderwidth 0
    ztk::class $F add insp
    frame $F.bar -borderwidth 0
    ztk::class $F.bar add ibar
    ttk::combobox $F.bar.chart -state readonly -width 20 -takefocus 1 -textvariable symbology::inspector::chartvar
    ztk::class $F.bar.chart add ichart
    ztk::accessible $F.bar.chart -name "Chart"
    ttk::button $F.bar.open -text "Open a chart…" -command symbology::inspector::Ask
    ztk::tooltip $F.bar.open "Opens an S-57 chart (.000) or a tile57 archive (.pmtiles) of your own. You can also drop the file on the chart. The file stays on this computer."
    frame $F.bar.zoom -borderwidth 0
    ztk::accessible $F.bar.zoom -role group -name "Zoom"
    foreach {name text cmd tip} {
        out − {symbology::inspector::zoom -1} "Zoom out (-)"
        in + {symbology::inspector::zoom 1} "Zoom in (+)"
        all "Whole chart" symbology::inspector::whole "Shows all of the chart (Home)"
    } {
        ttk::button $F.bar.zoom.$name -text $text -command $cmd
        if {$name ne "all"} {$F.bar.zoom.$name configure -width 3}
        ztk::tooltip $F.bar.zoom.$name $tip
        pack $F.bar.zoom.$name -side left -padx {0 6}
    }
    ztk::accessible $F.bar.zoom.out -name "Zoom out"
    ztk::accessible $F.bar.zoom.in -name "Zoom in"
    ttk::label $F.bar.at -text "" -anchor e
    ztk::class $F.bar.at add iplace
    ztk::class $F.bar.at add iat

    frame $F.well -borderwidth 1 -relief solid
    ztk::class $F.well add iwell
    canvas $C -highlightthickness 0 -borderwidth 0 -width 200 -height 120 -takefocus 1 -cursor crosshair
    ztk::class $C add iwell
    ztk::accessible $C -role image -description "The arrow keys move the chart. Plus and minus zoom. Enter shows the features in the middle."
    pack $C -fill both -expand 1

    bind $B.charts <<TreeviewSelect>> symbology::inspector::ChartPicked
    bind $F.bar.chart <<ComboboxSelected>> symbology::inspector::ChartChosen
    bind $B.picks.tree <<TreeviewSelect>> symbology::inspector::RowPicked
    bind $B <Configure> {if {"%W" eq $symbology::inspector::B} {symbology::inspector::Wrap %w}}
    bind $C <ButtonPress-1> {focus %W; symbology::inspector::Press %x %y}
    bind $C <B1-Motion> {symbology::inspector::Drag %x %y}
    bind $C <ButtonRelease-1> {symbology::inspector::Release %x %y}
    bind $C <Double-ButtonPress-1> {symbology::inspector::ZoomAt %x %y 1; break}
    bind $C <Motion> {symbology::inspector::Pointer %x %y}
    bind $C <Leave> {symbology::inspector::Pointer}
    bind $C <MouseWheel> {symbology::inspector::ZoomAt %x %y [expr {max(-1.0, min(1.0, %D / 240.0))}]; break}
    # A pinch comes as the wheel with Control too. The pinch has the scale.
    bind $C <Control-MouseWheel> break
    bind $C <<PinchBegan>> {set symbology::inspector::pinch 1}
    bind $C <<PinchMoved>> {symbology::inspector::Pinch %d}
    foreach {key x y} {Left -1 0 Right 1 0 Up 0 -1 Down 0 1} {
        bind $C <Key-$key> "symbology::inspector::Pan $x $y; break"
    }
    foreach {key cmd} {
        plus {zoom 1} equal {zoom 1} KP_Add {zoom 1} minus {zoom -1} KP_Subtract {zoom -1}
        Home whole Return PickMiddle KP_Enter PickMiddle space PickMiddle
    } {
        bind $C <Key-$key> "symbology::inspector::$cmd; break"
    }
    bind $C <FocusIn> symbology::inspector::Cross
    bind $C <FocusOut> symbology::inspector::Cross
    bind $C <Configure> symbology::inspector::Resized
    bind $F <Map> {if {"%W" eq $symbology::inspector::F} symbology::inspector::Schedule}
    bind .body <Configure> +symbology::inspector::Layout
    bind .body.detail.head <Configure> +symbology::inspector::Layout
    bind . <<SymbologyFile>> +symbology::inspector::Arrived
    tkdnd::drop_target register $F DND_Files
    bind $F <<Drop:DND_Files>> {symbology::inspector::Dropped %D}
    bind $F <<DropEnter>> {ztk::class $symbology::inspector::F.well add drop}
    bind $F <<DropLeave>> {ztk::class $symbology::inspector::F.well remove drop}

    symbology::keys::group "Inspector" {
        {{Up, Down, Left, Right} {Move the chart}}
        {{+, -} {Zoom in, zoom out}}
        {{Home} {The whole chart}}
        {{Enter} {The features in the middle of the chart}}
    }
    symbology::shell::mount browse $B inspector
    symbology::shell::mount whole $F inspector
    symbology::state::on tab symbology::inspector::TabChanged
    symbology::state::on item symbology::inspector::Schedule
    symbology::state::on place symbology::inspector::PlaceChanged
    symbology::state::on palette symbology::inspector::LookChanged
    symbology::state::on mariner symbology::inspector::LookChanged
    symbology::state::on scheme symbology::inspector::Schedule
    TabChanged
}

# ---- the commands -------------------------------------------------------------------

proc symbology::inspector::go {lon lat zoom} {
    variable view [list $lon $lat [Clamp $zoom]]
    Move
}

proc symbology::inspector::Clamp {zoom} {
    return [expr {max($symbology::inspect::zoommin, min($symbology::inspect::zoommax, $zoom))}]
}

proc symbology::inspector::zoom {step} {
    variable C
    ZoomAt [expr {[winfo width $C] / 2.0}] [expr {[winfo height $C] / 2.0}] $step
}

proc symbology::inspector::whole {} {
    variable C
    variable chart
    if {$chart eq ""} return
    go {*}[symbology::inspect fit [Box] [expr {[winfo width $C] - 24}] [expr {[winfo height $C] - 24}]]
}

proc symbology::inspector::shown {} {
    variable chart
    variable view
    variable picks
    variable picked
    variable current
    variable fault
    return [dict create chart [expr {$chart eq "" ? "" : [dict get $chart name]}] \
        kind [expr {$chart eq "" ? "" : [dict get $chart kind]}] view $view picked $picked \
        picks [lmap p $picks {list [dict get $p class] [dict get $p title]}] current $current error $fault]
}

# The text of the status bar. Another tab gets back the text from before.
proc symbology::inspector::Say {text} {
    variable before
    variable said
    set now [symbology::state::get status]
    if {$now ne $said} {set before $now}
    set said $text
    symbology::state::set status $text
}

# ---- the state -------------------------------------------------------------------------

proc symbology::inspector::Active {} {
    return [expr {[symbology::state::get tab] eq "inspector"}]
}

proc symbology::inspector::TabChanged {args} {
    variable before
    variable said
    Layout
    CopyButton
    if {![Active]} {
        if {$said ne "" && [symbology::state::get status] eq $said} {symbology::state::set status $before}
        set said {}
        return
    }
    Head
    Schedule
}

# A link, or a step of the history, moved the view.
proc symbology::inspector::PlaceChanged {key place} {
    variable view
    if {$place eq "" || $view eq "" || $place eq [Rounded]} return
    Schedule
}

# The palette or a mariner setting: the same view again.
proc symbology::inspector::LookChanged {args} {
    variable drawn {}
    Schedule
}

proc symbology::inspector::Schedule {args} {
    variable timer
    variable dirty 1
    after cancel $timer
    set timer [after 0 symbology::inspector::Tick]
}

proc symbology::inspector::Tick {} {
    variable timer {}
    variable dirty
    variable reading
    variable F
    variable live
    if {!$live || !$dirty || $reading || ![Active] || ![winfo viewable $F]} return
    set dirty 0
    Sync
}

# The view in the form of a link: about 1 m, and a hundredth of a zoom.
proc symbology::inspector::Rounded {} {
    variable view
    lassign $view lon lat zoom
    return [list [format %.5f $lon] [format %.5f $lat] [string trimright [string trimright [format %.2f $zoom] 0] .]]
}

# Runs an engine call. The status bar shows NAME and the time.
proc symbology::inspector::Timed {name args} {
    set t0 [clock microseconds]
    set result [{*}$args]
    set symbology::shell::lastcall [list $name [expr {([clock microseconds] - $t0) / 1000.0}]]
    symbology::shell::ShowCall
    return $result
}

# ---- the charts ------------------------------------------------------------------------

# Reads a data file. The result is {ok BYTES}, {wait {}} for a file of the
# page that comes later (the event <<SymbologyFile>>), or {none TEXT}.
proc symbology::inspector::Read {rel} {
    variable reading 1
    set code [catch {app::read $rel} result options]
    set reading 0
    if {!$code} {return [list ok $result]}
    if {[lrange [dict get $options -errorcode] 0 1] eq "TILE57 PENDING"} {return {wait {}}}
    return [list none $result]
}

proc symbology::inspector::Arrived {} {
    variable chart
    if {$chart eq "" && [Active]} Schedule
}

# The list of the charts. 0: the file is not here yet.
proc symbology::inspector::Load {} {
    variable charts
    if {[llength $charts]} {return 1}
    set list {}
    if {[dict get [app::config] cases]} {
        lassign [Read charts.json] state text
        if {$state eq "wait"} {return 0}
        if {$state eq "ok" && [catch {set list [symbology::inspect charts [app::json decode $text]]} msg]} {
            lappend symbology::errors "charts.json: $msg"
        }
    }
    set charts [concat $list [list [symbology::inspect sample]] $charts]
    Rows
    return 1
}

proc symbology::inspector::Rows {} {
    variable B
    variable F
    variable charts
    $B.charts delete [$B.charts children {}]
    foreach c $charts {
        set scale [dict get $c scale]
        $B.charts insert {} end -id [dict get $c name] \
            -values [list [dict get $c place] [expr {$scale eq "" ? "" : [symbology::cases scale $scale]}]]
    }
    $B.charts configure -height [llength $charts]
    $B.title configure -text [expr {[dict exists [lindex $charts 0] bytes] ? "Charts" : "NOAA charts"}]
    $F.bar.chart configure -values [lmap c $charts {dict get $c place}]
}

proc symbology::inspector::Entry {name} {
    variable charts
    foreach c $charts {
        if {[dict get $c name] eq $name} {return $c}
    }
    return {}
}

# The file of a chart in the folder of --enc or in the one for the charts of
# NOAA, or "". The folder has the form
# of the NOAA download, with a folder for each chart, or the files alone.
proc symbology::inspector::Far {name} {
    if {[dict get [app::config] web] || [symbology::places chart $name] eq ""} {return {}}
    foreach rel [list $name/$name.000 ENC_ROOT/$name/$name.000 $name.000] {
        if {![catch {app::file $rel}]} {return $rel}
    }
    return {}
}

# The path of the file of an entry, or an error.
proc symbology::inspector::File {entry} {
    return [app::file [expr {[dict exists $entry file] ? [dict get $entry file] : "[dict get $entry name].000"}]]
}

# 1 when the app can open the chart NAME. A chart of a folder goes into the
# list then.
proc symbology::inspector::has {name} {
    variable charts
    if {![Load]} {return 0}
    set entry [Entry $name]
    if {$entry ne "" && ([dict exists $entry bytes] || [dict get [app::config] web] || ![catch {File $entry}])} {return 1}
    set file [Far $name]
    if {$file eq ""} {return 0}
    # A chart of the list, such as the sample, without its file.
    if {$entry ne ""} {
        set i [lsearch -exact $charts $entry]
        lset charts $i [dict replace $entry file $file]
        return 1
    }
    lassign [symbology::places chart $name] scale w s e n
    lappend charts [dict create name $name place $name scale $scale lon {} lat {} zoom {} \
        box [list $w $s $e $n] file $file]
    Rows
    return 1
}

# The chart and the view of the state.
proc symbology::inspector::Sync {} {
    variable chart
    variable charts
    variable view
    variable placed
    if {![Load]} {
        Message "The list of the charts loads."
        return
    }
    set name [symbology::state::get item]
    set place [symbology::state::get place]
    if {[Entry $name] eq "" && ($name eq "" || ![symbology::placepage::Load] || ![has $name])} {
        set old $name
        set name [expr {$place eq "" ? "" : [symbology::inspect covering $charts {*}[lrange $place 0 1]]}]
        if {$name eq ""} {
            set name [dict get [lindex $charts 0] name]
            if {$place ne ""} {symbology::state::set place {}}
        }
        symbology::state::set item $name
        if {$old ne ""} {
            symbology::history::notice "This app does not have the chart $old. It shows [dict get [Entry $name] place]."
        }
    }
    set entry [Entry $name]
    set new [expr {$chart eq "" || [dict get $chart name] ne $name}]
    if {$new} {
        # The view of the old chart is not a place of the new one.
        set place [symbology::state::get place]
        if {$chart ne "" && $view ne "" && $place eq $placed} {set place {}}
        if {![Open $entry]} return
        if {$place eq ""} {
            set view [expr {[dict get $entry lon] eq "" ? [Fit] : [list [dict get $entry lon] [dict get $entry lat] [dict get $entry zoom]]}]
        }
    } else {
        set place [symbology::state::get place]
        # The user moved the view, and its picture is still to come.
        if {$view ne "" && $place eq $placed} {set place {}}
    }
    if {$place ne ""} {
        set placed $place
        lassign $place lon lat zoom
        set view [list $lon $lat [Clamp [expr {$zoom eq "" ? 14 : $zoom}]]]
    }
    Draw
    if {$new && $place eq "" && [dict get $chart kind] eq "cell"} First
    # The place of an item of the Where page: its feature is the pick.
    variable target
    lassign $target for id
    set target {}
    if {$for eq $name && $id ne "" && $place ne ""} {
        pick {*}[lrange $place 0 1]
        Drawn $id
    }
}

# Shows the chart NAME at a place, with the pick on the feature that draws
# the item ID there.
proc symbology::inspector::arrive {name place id} {
    variable target [list $name $id]
    # Also when the state has this place already.
    variable placed {}
    symbology::state::set tab inspector
    symbology::state::set item $name
    symbology::state::set place $place
    Schedule
}

# The settings with which the list of the places was made, where they differ
# from the defaults of the app and change the symbol of a danger.
variable symbology::inspector::listed {show_isolated_dangers_shallow 0 safety_contour 30 safety_depth 30}

# The place in the pick of the first feature that draws the item with the
# mariner settings, or -1.
proc symbology::inspector::Draws {id mariner} {
    variable chart
    variable picks
    set n -1
    foreach x $picks {
        incr n
        set i [dict get $x index]
        if {$i eq "" || [catch {engine::chartportray [dict get $chart handle] $i $mariner 0} got]} continue
        if {[regexp ":$id\\M" $got]} {return $n}
    }
    return -1
}

# Selects the first feature of the pick that draws the item. With no such
# feature nothing is selected, and the status bar says so, with the reason
# when it is known.
proc symbology::inspector::Drawn {id} {
    variable B
    variable chart
    variable listed
    set mariner [symbology::state::get mariner]
    set n [Draws $id $mariner]
    if {$n >= 0} {
        $B.picks.tree selection set p$n
        $B.picks.tree see p$n
        select $n
        return
    }
    variable current -1
    $B.picks.tree selection set {}
    Attributes
    Mark
    dbg::clear
    set text "No feature at this place draws $id."
    if {[Draws $id [dict merge $mariner $listed]] >= 0} {
        append text " The list was made with the shallow water dangers off, and a safety contour and depth of 30 m."
    } elseif {![dict get $chart complete]} {
        append text " An update can add it, and this chart is without some of its updates."
    }
    Say $text
    ztk::announce $text
}

# The view that fills the canvas with the chart.
proc symbology::inspector::Fit {} {
    variable C
    return [symbology::inspect fit [Box] [winfo width $C] [winfo height $C]]
}

proc symbology::inspector::Box {} {
    variable chart
    set box [dict get [Entry [dict get $chart name]] box]
    if {$box ne ""} {return $box}
    if {[dict get $chart kind] eq "archive"} {return [symbology::inspect header [lindex [dict get $chart source] 1]]}
    # The coverage of the chart.
    dict for {i g} [engine::chartgeometry [dict get $chart handle] [dict get $chart source] M_COVR] {
        set b [symbology::inspect box $g]
        if {$box eq ""} {set box $b; continue}
        lassign $b w s e n
        lassign $box w0 s0 e0 n0
        set box [list [expr {min($w, $w0)}] [expr {min($s, $s0)}] [expr {max($e, $e0)}] [expr {max($n, $n0)}]]
    }
    return [expr {$box eq "" ? {-180 -80 180 80} : $box}]
}

# Opens the chart of an entry in place of the open one. 0: it did not open.
proc symbology::inspector::Open {entry} {
    variable B
    variable chart
    variable drawn
    variable target
    set name [dict get $entry name]
    Close
    Head $entry
    if {[$B.charts selection] ne [list $name]} {$B.charts selection set [list $name]}
    $B.charts see $name
    if {[dict exists $entry bytes]} {
        set source [list -bytes [dict get $entry bytes]]
    } elseif {![dict get [app::config] web]} {
        # The path, and not the bytes: the engine then reads the updates too.
        if {[catch {File $entry} path]} {
            set target {}
            Message "The chart of [dict get $entry place] did not load: $path"
            return 0
        }
        set source [list $path]
    } else {
        Message "The chart of [dict get $entry place] loads."
        lassign [Read $name.000] state bytes
        if {$state eq "wait"} {return 0}
        # Another chart was selected while the page got the file.
        if {[symbology::state::get item] ne $name || ![Active]} {
            Schedule
            return 0
        }
        if {$state eq "none"} {
            set target {}
            Message "The chart of [dict get $entry place] did not load: $bytes"
            return 0
        }
        set source [list -bytes $bytes]
    }
    if {[catch {
        set h [Timed "chart open $name" engine::chartopen $source]
        set chart [dict create name $name handle $h kind [engine::chartkind $h] source $source geometry {} {*}[engine::chartupdate $h]]
    } msg]} {
        set target {}
        Message "$name did not open: $msg"
        return 0
    }
    set drawn {}
    Head $entry
    Say "Opened the chart of [dict get $entry place]."
    return 1
}

proc symbology::inspector::Close {} {
    variable chart
    variable base {}
    Clear
    if {$chart eq ""} return
    engine::chartclose [dict get $chart handle]
    set chart {}
}

# The head of the detail: the place, and the chart.
proc symbology::inspector::Head {{entry {}}} {
    variable chart
    variable chartvar
    if {$entry eq "" && $chart ne ""} {set entry [Entry [dict get $chart name]]}
    if {$entry eq ""} return
    set chartvar [dict get $entry place]
    .body.detail.head.id configure -text [dict get $entry place]
    if {[dict exists $entry bytes]} {
        set text "Your file. It stays on this computer."
        if {[dict get $entry kind] eq "archive"} {
            append text " An archive has no source features, so the panels below cannot show its rules. Open the .000 file for that."
        } else {
            append text " Without its updates."
        }
    } else {
        set text "NOAA chart [dict get $entry name], scale [symbology::cases scale [dict get $entry scale]]. Not for navigation."
        if {$chart ne "" && [dict get $chart name] eq [dict get $entry name]} {
            if {![dict get $chart complete]} {
                append text " Without some of its updates."
            } elseif {[dict get $chart update] > 0} {
                append text " With its updates, the last is [dict get $chart update]."
            }
        }
    }
    .body.detail.head.desc configure -text $text
    CopyButton
}

# A link to a file of the user opens on no other computer.
proc symbology::inspector::CopyButton {} {
    set own [expr {[Active] && [dict exists [Entry [symbology::state::get item]] bytes]}]
    ztk::class .body.detail.head.copy [expr {$own ? "add" : "remove"}] gone
}

proc symbology::inspector::Show {name} {
    if {$name eq [symbology::state::get item]} return
    symbology::state::set place {}
    symbology::state::set item $name
}

proc symbology::inspector::ChartPicked {} {
    variable B
    set name [lindex [$B.charts selection] 0]
    if {$name ne ""} {Show $name}
}

proc symbology::inspector::ChartChosen {} {
    variable F
    variable charts
    set i [$F.bar.chart current]
    if {$i >= 0} {Show [dict get [lindex $charts $i] name]}
}

# ---- a chart of the user ------------------------------------------------------------------

proc symbology::inspector::Ask {} {
    if {[catch {app::pick} d]} {
        Refuse $d
    } elseif {$d ne ""} {
        add [dict get $d name] [dict get $d bytes]
    }
}

proc symbology::inspector::Dropped {paths} {
    if {[catch {app::dropped [lindex $paths 0]} d]} {
        Refuse $d
    } else {
        add [dict get $d name] [dict get $d bytes]
    }
}

proc symbology::inspector::Refuse {text} {
    symbology::history::notice "[string toupper [string index $text 0]][string range $text 1 end]."
}

# The chart goes to the top of the list. The same name again replaces the
# chart before it.
proc symbology::inspector::add {name bytes} {
    variable charts
    variable chart
    Load
    symbology::history::notice ""
    set kind [expr {[string match PMTiles* $bytes] ? "archive" : "cell"}]
    # A chart of the list keeps its name in the links.
    set id [regsub {\.[^.]*$} $name {}]
    if {[Entry $id] ne "" && ![dict exists [Entry $id] bytes]} {set id $name}
    set charts [concat [list [dict create name $id place $name scale {} lon {} lat {} zoom {} box {} bytes $bytes kind $kind]] \
        [lmap c $charts {if {[dict get $c name] eq $id} continue; set c}]]
    if {$chart ne "" && [dict get $chart name] eq $id} Close
    Rows
    symbology::state::set tab inspector
    symbology::state::set place {}
    symbology::state::set item $id
    Schedule
}

# ---- the picture ------------------------------------------------------------------------------

proc symbology::inspector::Density {} {
    return [symbology::params screen]
}

# A text in place of the chart.
proc symbology::inspector::Message {text} {
    variable C
    variable F
    variable base {}
    variable fault $text
    $C delete all
    $C configure -zoom 1 -background [dict get [symbology::theme colors [app::theme]] --surface]
    $C view center 0 0
    $C create text 0 0 -text $text -anchor center -justify center -tags message \
        -width [expr {max(120, [winfo width $C] - 48)}] -fill [dict get [symbology::theme colors [app::theme]] --fg]
    ztk::accessible $C -name $text
    Say $text
    update idletasks
}

proc symbology::inspector::Draw {} {
    variable C
    variable chart
    variable photo
    variable margin
    variable view
    variable base
    variable drawn
    variable fault
    if {$chart eq ""} return
    set w [winfo width $C]
    set h [winfo height $C]
    if {$w < 8 || $h < 8} return
    if {[list $w $h $view] eq $drawn} {
        # The picture is right, but a move can have scaled it.
        $C configure -zoom 1
        $C view center 0 0
        Cross
        Pointer
        return
    }
    lassign $view lon lat zoom
    set d [Density]
    set palette [symbology::state::get palette]
    # The hatch of an enlarged chart would cover what the person looks at.
    set settings [dict merge {show_overscale 0} [symbology::state::get mariner] [dict create scheme $palette size_scale $d]]
    set size [lmap v [list $w $h] {expr {(int($v) / 2 + $margin) * 2 * $d}}]
    variable cost
    set t0 [clock milliseconds]
    if {[catch {
        Timed [format "chart picture %s zoom %.4g" [dict get $chart name] $zoom] engine::chartpicture [dict get $chart handle] [list $lon $lat] [expr {$zoom + log($d) / log(2)}] $size $settings
    } picture]} {
        Message "The picture failed: $picture"
        return
    }
    set fault {}
    $photo configure -data $picture -density $d
    set cost [expr {[clock milliseconds] - $t0}]
    set base $view
    set drawn [list $w $h $view]
    $C delete message picture
    $C configure -zoom 1 -background [engine::hex NODTA $palette]
    $C create image 0 0 -image $photo -anchor center -tags picture
    $C lower picture
    $C view center 0 0
    ztk::accessible $C -name "The chart [dict get [Entry [dict get $chart name]] place]"
    variable placed [Rounded]
    symbology::state::set place $placed
    Mark
    Cross
    Pointer
}

# Moves and scales the last picture to the view. The engine draws when the
# input rests. The app answers no input while it draws, and a browser needs
# a second or two for a large view. So a slow picture waits longer: a short
# stop between two steps of the wheel starts no draw.
proc symbology::inspector::Move {} {
    variable C
    variable view
    variable base
    variable timer
    variable dirty
    if {$base eq ""} return
    lassign $view lon lat zoom
    set z [lindex $base 2]
    lassign [symbology::inspect px $lon $lat $z] x y
    lassign [symbology::inspect px {*}[lrange $base 0 1] $z] x0 y0
    $C configure -zoom [expr {max(0.02, min(60, pow(2, $zoom - $z)))}]
    $C view center [expr {$x - $x0}] [expr {$y - $y0}]
    Cross
    after cancel $timer
    variable cost
    set timer [after [expr {max(90, min(1500, $cost))}] symbology::inspector::Rest]
}

proc symbology::inspector::Rest {} {
    variable timer {}
    variable dirty
    if {![Active]} return
    if {$dirty} {return [Tick]}
    Draw
}

proc symbology::inspector::Resized {} {
    variable C
    variable drawn
    variable chart
    if {$chart eq ""} {
        $C itemconfigure message -width [expr {max(120, [winfo width $C] - 48)}]
        $C view center 0 0
        return
    }
    if {[lrange $drawn 0 1] ne [list [winfo width $C] [winfo height $C]]} Move
}

# The place of a point of the canvas window.
proc symbology::inspector::Place {x y} {
    variable C
    variable view
    lassign $view lon lat zoom
    lassign [symbology::inspect px $lon $lat $zoom] cx cy
    return [symbology::inspect lonlat [expr {$cx + $x - [winfo width $C] / 2.0}] [expr {$cy + $y - [winfo height $C] / 2.0}] $zoom]
}

# ---- the input ----------------------------------------------------------------------------------

proc symbology::inspector::Press {x y} {
    variable view
    variable drag [list $x $y $view]
    variable moved 0
    variable pinch 0
}

proc symbology::inspector::Drag {x y} {
    variable C
    variable drag
    variable moved
    variable pinch
    variable base
    if {$drag eq "" || $pinch || $base eq ""} return
    lassign $drag x0 y0 from
    if {!$moved && hypot($x - $x0, $y - $y0) < 4} return
    if {!$moved} {$C configure -cursor fleur}
    set moved 1
    lassign $from lon lat zoom
    lassign [symbology::inspect px $lon $lat $zoom] cx cy
    go {*}[symbology::inspect lonlat [expr {$cx - $x + $x0}] [expr {$cy - $y + $y0}] $zoom] $zoom
}

# A press with no drag picks.
proc symbology::inspector::Release {x y} {
    variable C
    variable drag
    variable moved
    variable pinch
    variable base
    if {$drag eq ""} return
    set drag {}
    $C configure -cursor crosshair
    if {!$moved && !$pinch && $base ne ""} {pick {*}[Place $x $y]}
    set pinch 0
}

# STEP zoom levels, and the place under the point stays there.
proc symbology::inspector::ZoomAt {x y step} {
    variable C
    variable view
    variable base
    if {$base eq ""} return
    set zoom [Clamp [expr {[lindex $view 2] + $step}]]
    lassign [Place $x $y] lon lat
    lassign [symbology::inspect px $lon $lat $zoom] px py
    go {*}[symbology::inspect lonlat [expr {$px - $x + [winfo width $C] / 2.0}] \
        [expr {$py - $y + [winfo height $C] / 2.0}] $zoom] $zoom
}

# SCALE is the scale since the start of the pinch.
proc symbology::inspector::Pinch {scale} {
    variable pinch
    variable C
    if {![string is double -strict $scale] || $scale <= 0} return
    if {!$pinch} {set pinch 1}
    set step [expr {log($scale / double($pinch)) / log(2)}]
    set pinch $scale
    lassign [winfo pointerxy $C] X Y
    set x [expr {$X - [winfo rootx $C]}]
    set y [expr {$Y - [winfo rooty $C]}]
    if {$x < 0 || $y < 0 || $x > [winfo width $C] || $y > [winfo height $C]} {
        set x [expr {[winfo width $C] / 2.0}]
        set y [expr {[winfo height $C] / 2.0}]
    }
    ZoomAt $x $y $step
}

# One arrow key: an eighth of the canvas.
proc symbology::inspector::Pan {dx dy} {
    variable C
    variable view
    variable base
    if {$base eq ""} return
    set w [winfo width $C]
    set h [winfo height $C]
    go {*}[Place [expr {$w / 2.0 + $dx * $w / 8.0}] [expr {$h / 2.0 + $dy * $h / 8.0}]] [lindex $view 2]
}

proc symbology::inspector::PickMiddle {} {
    variable view
    variable base
    if {$base ne ""} {pick {*}[lrange $view 0 1]}
}

# The place under the pointer, or the middle of the chart.
proc symbology::inspector::Pointer {{x {}} {y {}}} {
    variable F
    variable view
    variable base
    if {$base eq ""} {
        $F.bar.at configure -text ""
        return
    }
    set at [expr {$x eq "" ? [lrange $view 0 1] : [Place $x $y]}]
    set text "zoom [format %.1f [lindex $view 2]]"
    if {[winfo width $F.bar] >= 620} {set text "[symbology::cases place {*}$at]   $text"}
    $F.bar.at configure -text $text
}

# ---- the pick --------------------------------------------------------------------------------------

proc symbology::inspector::Clear {} {
    variable B
    variable C
    variable picks {}
    variable picked {}
    variable current -1
    $B.picks.tree delete [$B.picks.tree children {}]
    $B.picks.tree configure -emptytext "Click the chart to see what is there."
    $B.at.place configure -text ""
    Attributes
    $C delete mark
    dbg::clear
}

proc symbology::inspector::pick {lon lat} {
    variable B
    variable chart
    variable view
    variable picks
    variable picked
    variable current
    if {$chart eq ""} return
    set h [dict get $chart handle]
    set zoom [expr {[lindex $view 2] + log([Density]) / log(2)}]
    set hits {}
    if {[catch {
        if {[dict get $chart kind] eq "cell"} {
            foreach i [Timed "chart at [dict get $chart name]" engine::chartat $h $lon $lat $zoom [symbology::state::get mariner]] {
                lappend hits [dict merge [engine::chartfeature $h $i] [dict create index $i]]
            }
            Geometry [lsort -unique [lmap x $hits {dict get $x class}]]
            set hits [lmap x $hits {
                set i [dict get $x index]
                dict set x geometry [expr {[dict exists $chart geometry $i] ? [dict get $chart geometry $i] : {}}]
            }]
        } else {
            foreach x [Timed "chart query [dict get $chart name]" engine::chartquery $h [list $lon $lat] $zoom] {
                lappend hits [dict merge $x {index {} geometry {}}]
            }
        }
    } msg]} {
        Say "The pick failed: $msg"
        return
    }
    # The new rows give no selection of the old ones.
    set picks {}
    set current -1
    $B.picks.tree delete [$B.picks.tree children {}]
    set picked [list $lon $lat]
    foreach x [symbology::inspect order $hits $lon $lat [lindex $view 2]] {
        set class [dict get $x class]
        set info [Info $class [dict get $x attrs]]
        dict set x info $info
        set attrs [dict get $x attrs]
        if {$class eq "SOUNDG"} {dict set attrs VALSOU [symbology::inspect depth [dict get $x geometry] $lon $lat]}
        dict set x title [symbology::inspect title $class [dict get $info name] $attrs]
        lappend picks $x
    }
    set n 0
    foreach x $picks {
        $B.picks.tree insert {} end -id p$n -values [list [dict get $x title] [dict get $x class]]
        incr n
    }
    $B.at.place configure -text [symbology::cases place $lon $lat]
    $B.picks.tree configure -emptytext "The chart has no feature at this place."
    Say [expr {$n == 1 ? "1 feature at this place." : "$n features at this place."}]
    if {$n} {
        ztk::announce "$n features. [dict get [lindex $picks 0] title]"
        $B.picks.tree selection set p0
        $B.picks.tree see p0
        select 0
    } else {
        Attributes
        Mark
        dbg::clear
    }
}

# The name and the attributes of a class. A class with no entry has its
# acronym as the name. The record of a feature can have an attribute that
# the class does not list, such as the date of its source.
proc symbology::inspector::Info {class attrs} {
    if {[catch {engine::attributes $class} info]} {set info [dict create name $class attributes {}]}
    set known [lmap a [dict get $info attributes] {dict get $a acronym}]
    foreach k [dict keys $attrs] {
        if {$k ni $known && ![catch {engine::attribute $k} a]} {dict lappend info attributes $a}
    }
    return $info
}

# Reads the geometry of the classes that have none yet.
proc symbology::inspector::Geometry {classes} {
    variable chart
    set want {}
    foreach class $classes {
        if {![dict exists $chart classes $class]} {
            lappend want $class
            dict set chart classes $class 1
        }
    }
    if {![llength $want]} return
    dict set chart geometry [dict merge [dict get $chart geometry] \
        [engine::chartgeometry [dict get $chart handle] [dict get $chart source] $want]]
}

proc symbology::inspector::RowPicked {} {
    variable B
    set id [lindex [$B.picks.tree selection] 0]
    if {[string match p* $id]} {select [string range $id 1 end]}
}

# Shows the feature of row N: its attributes, its mark, and its rules.
proc symbology::inspector::select {n} {
    variable chart
    variable picks
    variable current
    if {$n == $current || $n >= [llength $picks]} return
    set current $n
    Attributes
    Mark
    set i [dict get [lindex $picks $n] index]
    if {$i eq ""} {
        dbg::clear
        return
    }
    set cmd [list engine::chartportray [dict get $chart handle] $i]
    if {[catch {Timed "chart portray [dict get $chart name]" {*}$cmd [symbology::state::get mariner] 1} result]} {
        dbg::clear
        dbg::log error $result
        return
    }
    dbg::show $result -rerun $cmd
}

proc symbology::inspector::Attributes {} {
    variable B
    variable picks
    variable current
    set t $B.attrs.tree
    $t delete [$t children {}]
    set x [lindex $picks $current]
    foreach w {name class attrs} {ztk::class $B.$w [expr {$x eq "" ? "add" : "remove"}] gone}
    if {$x eq ""} return
    set info [dict get $x info]
    $B.name configure -text [dict get $x title]
    set prim [expr {[dict exists $x prim] ? ", [dict get $x prim]" : ""}]
    $B.class configure -text "[dict get $info name] ([dict get $x class])$prim"
    set rows [symbology::inspect words $info [dict get $x attrs]]
    $t configure -emptytext "The feature has no attribute."
    set n 0
    foreach row $rows {
        lassign $row name value
        $t insert {} end -id a[incr n] -values [list $name $value]
    }
    # The list has the height of its rows, and the features get the rest.
    $t configure -height [expr {max(3, min(16, $n))}]
}

proc symbology::inspector::CopyValue {} {
    variable B
    set id [lindex [$B.attrs.tree selection] 0]
    if {$id eq ""} return
    lassign [$B.attrs.tree item $id -values] name value
    symbology::browse::copy $value $name
}

# The first pick of a chart: the light that is nearest to the middle of the
# view, else a buoy or a beacon, else the middle, so that the lists and the
# panels have content.
proc symbology::inspector::First {} {
    variable view
    foreach classes {LIGHTS {BOYLAT BOYSPP BOYCAR BOYSAW BOYISD BCNLAT BCNSPP BCNCAR}} {
        set p [Nearest $classes]
        if {$p ne ""} {return [pick {*}$p]}
    }
    pick {*}[lrange $view 0 1]
}

# The point feature of the classes that is nearest to the middle of the
# view, and is in it, or "".
proc symbology::inspector::Nearest {classes} {
    variable C
    variable chart
    variable view
    if {[catch {Geometry $classes} msg]} {
        lappend symbology::errors "the first pick: $msg"
        return {}
    }
    lassign $view lon lat zoom
    lassign [symbology::inspect px $lon $lat $zoom] cx cy
    set w [expr {[winfo width $C] / 2.0 - 20}]
    set h [expr {[winfo height $C] / 2.0 - 20}]
    set best {}
    set least 1e12
    foreach class $classes {
        foreach i [engine::chartfeatures [dict get $chart handle] $class] {
            if {![dict exists $chart geometry $i]} continue
            set p [lindex [symbology::inspect lines [dict get $chart geometry $i]] 0 0]
            lassign [symbology::inspect px {*}$p $zoom] x y
            if {abs($x - $cx) > $w || abs($y - $cy) > $h} continue
            set d [expr {hypot($x - $cx, $y - $cy)}]
            if {$d < $least} {
                set least $d
                set best $p
            }
        }
    }
    return $best
}

# ---- the marks on the chart -------------------------------------------------------------------------

# A point of the chart on the canvas.
proc symbology::inspector::At {p x0 y0 zoom} {
    lassign [symbology::inspect px {*}$p $zoom] x y
    return [list [expr {$x - $x0}] [expr {$y - $y0}]]
}

# The outline of the selected feature, or a ring about a point. A light
# line below the colour keeps it clear on each palette. A pick with no
# geometry has a cross at the place.
proc symbology::inspector::Mark {} {
    variable C
    variable base
    variable picks
    variable picked
    variable current
    $C delete mark
    if {$base eq "" || $picked eq ""} return
    lassign $base lon lat zoom
    lassign [symbology::inspect px $lon $lat $zoom] x0 y0
    set x [lindex $picks $current]
    set lines {}
    if {$x ne ""} {set lines [symbology::inspect lines [dict get $x geometry]]}
    set ring 0
    foreach {colour width} {#ffffff 5 #d9480f 2.5} {
        foreach line $lines {
            if {[llength $line] < 2} continue
            set xy {}
            foreach p $line {lappend xy {*}[At $p $x0 $y0 $zoom]}
            $C create line $xy -fill $colour -width $width -joinstyle round -tags {mark outline}
        }
        # The soundings of a feature can be thousands: only the near one.
        set points [lmap line $lines {if {[llength $line] != 1} continue; lindex $line 0}]
        if {[llength $points]} {
            set best {}
            set least 1e12
            foreach p $points {
                set d [expr {hypot([lindex $p 0] - [lindex $picked 0], [lindex $p 1] - [lindex $picked 1])}]
                if {$d < $least} {set least $d; set best $p}
            }
            lassign [At $best $x0 $y0 $zoom] cx cy
            set r 16
            $C create oval [expr {$cx - $r}] [expr {$cy - $r}] [expr {$cx + $r}] [expr {$cy + $r}] \
                -outline $colour -width $width -fill {} -tags {mark ring}
            set ring 1
        }
        if {!$ring} {
            lassign [At $picked $x0 $y0 $zoom] cx cy
            foreach {dx dy} {-1 0 1 0 0 -1 0 1} {
                $C create line [expr {$cx + 4 * $dx}] [expr {$cy + 4 * $dy}] [expr {$cx + 11 * $dx}] [expr {$cy + 11 * $dy}] \
                    -fill $colour -width $width -capstyle round -tags {mark cross}
            }
        }
    }
}

# With the focus of the keys, the middle of the chart has a cross: Enter
# picks there.
proc symbology::inspector::Cross {} {
    variable C
    variable view
    variable base
    $C delete middle
    if {$base eq "" || [focus] ne $C || !$symbology::keys::used} return
    set z [lindex $base 2]
    lassign [symbology::inspect px {*}[lrange $base 0 1] $z] x0 y0
    lassign [At [lrange $view 0 1] $x0 $y0 $z] cx cy
    set k [expr {1.0 / [$C cget -zoom]}]
    foreach {colour width} {#ffffff 4 #1a1915 1.5} {
        foreach {dx dy} {1 0 0 1} {
            $C create line [expr {$cx - 9 * $dx * $k}] [expr {$cy - 9 * $dy * $k}] \
                [expr {$cx + 9 * $dx * $k}] [expr {$cy + 9 * $dy * $k}] -fill $colour -width [expr {$width * $k}] -tags middle
        }
    }
}

# ---- the layout ----------------------------------------------------------------------------------------

proc symbology::inspector::Wrap {width} {
    variable B
    foreach w {name class} {$B.$w configure -wraplength [expr {max(120, $width - 24)}]}
}

# In a narrow window, the chart is over the lists, and a list box of the
# charts is in the bar. The splitter sets the width of the detail for the
# other tabs.
proc symbology::inspector::Layout {} {
    variable narrow
    set now [expr {[Active] && [winfo width .body] > 1 && [winfo width .body] < 760}]
    if {$now} {
        ztk::class .body add insp
        flex .body.detail -basis 0 -grow 3 -shrink 1
    } elseif {$narrow} {
        ztk::class .body remove insp
        symbology::splitter::Layout .body.split
    }
    set narrow $now
    .body.detail.head.desc configure -wraplength [expr {[Active] ? max(120, [winfo width .body.detail.head] - 120) : 0}]
}
