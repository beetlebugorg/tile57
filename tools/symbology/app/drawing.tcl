# The Drawing page of the detail: the picture of the selected item at each
# parameter of its kind, and the controls of the parameters.
#
#   symbology::drawing::mount FRAME        ;# makes the page in FRAME
#   symbology::drawing::values KIND        ;# the parameters of the user, a dict
#   symbology::drawing::set KIND NAME V    ;# one parameter, on its range and step
#   symbology::drawing::reset KIND         ;# back to the defaults
#   symbology::drawing::shown              ;# the last result of picture::draw
#
# FRAME has the calm line FRAME.empty of the shell. The page takes its place,
# and shows the same text when no symbol, line style, or pattern is selected.
#
# Each kind keeps its parameters while the app runs. A change draws the
# picture again at most each 60 ms, and the last value always draws. A page
# that is not on the screen draws at its next show.
#
# The Grounds page uses the same parameters. It listens with
# "symbology::drawing::on CMD": CMD runs after each change.

namespace eval symbology::drawing {
    variable frame {}
    # Kind -> the parameters.
    variable params {}
    # The kind of the controls on the page.
    variable built {}
    # The variables of the controls: slider, box, and flag, by name.
    variable S
    variable B
    variable palette day
    variable ground {}
    variable photo {}
    variable last {}
    variable listeners {}
    # The throttle: the timer, the time of the last drawing, and the delay.
    variable timer {}
    variable drawnat 0
    variable delay 60
    # 1 when the page is behind the state.
    variable dirty 1
    array set S {}
    array set B {}
}

proc symbology::drawing::mount {f} {
    variable frame $f
    variable photo
    ztk::style add [app::text detail.css]
    ::set photo [image create photo]

    frame $f.view -borderwidth 0
    ztk::class $f.view add dpage
    symbology::picture::None $f
    frame $f.view.main -borderwidth 0
    ztk::class $f.view.main add dmain
    symbology::well::create $f.view.main.well
    # The label is made before the note, so the order on the page is the
    # well, the note, and the facts.
    ttk::label $f.view.main.note -text "" -anchor w -justify left
    ztk::class $f.view.main.note add caution
    ztk::accessible $f.view.main.note -role status
    ttk::label $f.view.main.facts -text "" -anchor w -justify left
    ztk::class $f.view.main.facts add facts

    frame $f.view.controls -borderwidth 0
    ztk::class $f.view.controls add controls

    bind $f.view <Configure> [list symbology::drawing::Resize %W %w]
    bind $f.view.main <Configure> [list symbology::picture::Wrap %W %w]
    bind $f <Map> symbology::drawing::Shown
    foreach key {tab item palette ground} {
        symbology::state::on $key symbology::drawing::StateChanged
    }
    symbology::state::on scheme symbology::drawing::StateChanged
    symbology::shell::mount detail $f.view
    Sync
}

# ---- the parameters ---------------------------------------------------------------

proc symbology::drawing::values {kind} {
    variable params
    if {![dict exists $params $kind]} {
        dict set params $kind [symbology::params defaults $kind]
        # The anchor point stays off for a person who turned it off, also
        # after a reset and at the next start.
        if {$kind eq "symbol"} {
            dict set params symbol pivot [expr {![string is false -strict [app::prefs get drawing.anchor 1]]}]
        }
    }
    return [dict get $params $kind]
}

proc symbology::drawing::set {kind name v} {
    variable params
    ::set old [values $kind]
    if {![dict exists $old $name]} {error "no parameter \"$name\" of $kind"}
    ::set new [symbology::params clamp $kind [dict replace $old $name $v]]
    dict set params $kind $new
    Fill
    if {$new ne $old} Changed
    return [dict get $new $name]
}

# The window is on a screen of another density. A pixel ratio that the
# person picked stays.
proc symbology::drawing::screen {was now} {
    variable params
    dict for {kind d} $params {
        if {[dict get $d ratio] == $was} {dict set params $kind ratio $now}
    }
    Fill
    Changed
}

proc symbology::drawing::reset {kind} {
    variable params
    dict unset params $kind
    values $kind
    Fill
    Changed
}

proc symbology::drawing::on {cmd} {
    variable listeners
    lappend listeners $cmd
}

proc symbology::drawing::Changed {} {
    variable listeners
    Schedule
    foreach cmd $listeners {uplevel #0 $cmd}
}

proc symbology::drawing::shown {} {
    variable last
    return $last
}

# ---- the state ----------------------------------------------------------------------

proc symbology::drawing::StateChanged {key value} Sync

# The page or the calm line, and the controls of the kind.
proc symbology::drawing::Sync {} {
    variable frame
    variable built
    variable palette
    lassign [symbology::picture::target] kind id
    if {$kind ni {symbol linestyle pattern} || $id eq ""} {
        symbology::picture::Page $frame 0
        return
    }
    symbology::picture::Page $frame 1
    if {$built ne $kind} {Controls $kind}
    ::set palette [symbology::state::get palette]
    Grounds $kind $id
    Schedule
}

# ---- the controls -------------------------------------------------------------------

proc symbology::drawing::Controls {kind} {
    variable frame
    variable built $kind
    variable S
    variable B
    ::set c $frame.view.controls
    foreach w [winfo children $c] {destroy $w}

    ::set row [Row palette Palette]
    frame $row.pick -borderwidth 0
    ztk::accessible $row.pick -name "Palette of the picture" -role radiogroup
    ztk::class $row.pick add segments
    foreach p {day dusk night} {
        ttk::radiobutton $row.pick.$p -text [string totitle $p] -style Toolbutton \
            -variable symbology::drawing::palette -value $p \
            -command [list symbology::state::set palette $p]
        bind $row.pick.$p <Key-Left> {symbology::drawing::PaletteStep -1; break}
        bind $row.pick.$p <Key-Right> {symbology::drawing::PaletteStep 1; break}
        pack $row.pick.$p -side left
    }
    grid $row.pick -row 0 -column 1 -columnspan 3 -sticky w

    ::set row [Row ground Ground]
    ttk::combobox $row.pick -state readonly -width 30 \
        -textvariable symbology::drawing::ground
    ztk::accessible $row.pick -name "Ground under the item"
    ztk::tooltip $row.pick "The area colour under the item (F4). The choice stays until you pick Usual."
    bind $row.pick <<ComboboxSelected>> symbology::drawing::GroundPicked
    grid $row.pick -row 0 -column 1 -columnspan 3 -sticky ew

    foreach p [symbology::params table $kind] {
        ::set name [dict get $p name]
        ::set label [dict get $p label]
        ::set min [dict get $p min]
        ::set max [dict get $p max]
        ::set step [dict get $p step]
        if {$name in {pivot extent}} {
            frame $c.$name -borderwidth 0
            ztk::class $c.$name add param
            ttk::checkbutton $c.$name.flag -text $label -variable symbology::drawing::B($name) \
                -command [list symbology::drawing::Flag $kind $name]
            pack $c.$name.flag -side left
            continue
        }
        ::set row [Row $name $label]
        ttk::scale $row.slide -from $min -to $max -orient horizontal -length 90 \
            -variable symbology::drawing::S($name) \
            -command [list symbology::drawing::Slide $kind $name]
        ztk::accessible $row.slide -name $label
        ::set wrap [expr {$name in $symbology::params::angles}]
        ttk::spinbox $row.box -from $min -to $max -increment $step -width 6 -wrap $wrap \
            -textvariable symbology::drawing::B($name) \
            -command [list symbology::drawing::Typed $kind $name]
        ::set unit [dict get $p unit]
        ztk::accessible $row.box -name [string trimright "$label $unit"]
        ttk::label $row.unit -text $unit -width 3
        ztk::class $row.unit add unit
        bind $row.box <Key-Return> [list symbology::drawing::Typed $kind $name]
        bind $row.box <Key-KP_Enter> [list symbology::drawing::Typed $kind $name]
        bind $row.box <FocusOut> [list symbology::drawing::Typed $kind $name]
        foreach {keys n} {{Left Down} -1 {Right Up} 1 Prior 10 Next -10} {
            foreach key $keys {
                bind $row.slide <Key-$key> "[list symbology::drawing::Step $kind $name $n]; break"
            }
        }
        bind $row.slide <Key-Home> "[list symbology::drawing::set $kind $name $min]; break"
        bind $row.slide <Key-End> "[list symbology::drawing::set $kind $name $max]; break"
        grid $row.slide -row 0 -column 1 -sticky ew
        grid $row.box -row 0 -column 2 -padx {8 4}
        grid $row.unit -row 0 -column 3
    }

    frame $c.reset -borderwidth 0
    ztk::class $c.reset add param
    ttk::button $c.reset.b -text "Reset" -command [list symbology::drawing::reset $kind]
    ztk::tooltip $c.reset.b "The defaults of each parameter. The palette, the ground, and the choice of the anchor point stay."
    pack $c.reset.b -side left
    Fill
}

# One row of the controls: the label, and a grid for the control.
proc symbology::drawing::Row {name label} {
    variable frame
    ::set row $frame.view.controls.$name
    frame $row -borderwidth 0
    ztk::class $row add param
    ttk::label $row.label -text $label -width 11 -anchor w
    grid $row.label -row 0 -column 0 -sticky w
    grid columnconfigure $row 1 -weight 1
    return $row
}

# The controls get the values of the parameters.
proc symbology::drawing::Fill {} {
    variable built
    variable S
    variable B
    if {$built eq ""} return
    dict for {name v} [values $built] {
        ::set S($name) $v
        ::set B($name) $v
    }
}

proc symbology::drawing::Slide {kind name v} {set $kind $name $v}

proc symbology::drawing::Step {kind name n} {
    foreach p [symbology::params table $kind] {
        if {[dict get $p name] ne $name} continue
        ::set v [expr {[dict get [values $kind] $name] + $n * [dict get $p step]}]
        if {$name ni $symbology::params::angles} {
            ::set v [expr {min(max($v, [dict get $p min]), [dict get $p max])}]
        }
        set $kind $name $v
    }
}

# A typed value. A text that is not a number gives the old value back.
proc symbology::drawing::Typed {kind name} {
    variable B
    variable built
    # A box of the last kind loses the focus while its controls go away.
    if {$kind ne $built} return
    ::set v [string trim $B($name)]
    ::set old [dict get [values $kind] $name]
    if {$v eq $old} return
    if {![string is double -strict $v]} {
        ::set B($name) $old
        return
    }
    set $kind $name $v
}

proc symbology::drawing::Flag {kind name} {
    variable B
    set $kind $name $B($name)
    if {$name eq "pivot"} {app::prefs set drawing.anchor $B($name)}
}

proc symbology::drawing::PaletteStep {dir} {
    variable frame
    ::set names {day dusk night}
    ::set i [lsearch -exact $names [symbology::state::get palette]]
    ::set p [lindex $names [expr {($i + $dir + 3) % 3}]]
    symbology::state::set palette $p
    focus $frame.view.controls.palette.pick.$p
}

# The list of the grounds. The first line is the usual ground of the item.
proc symbology::drawing::Grounds {kind id} {
    variable frame
    variable ground
    ::set c $frame.view.controls
    # The short text: the source of the usual ground is in the facts.
    ::set usual [symbology::picture::usual $kind $id]
    ::set short "Usual: [string tolower [symbology::ground name [dict get $usual token]]]"
    ::set list [list $short]
    foreach g [symbology::ground list] {
        lappend list [symbology::ground label [dict get $g token]]
    }
    $c.ground.pick configure -values $list
    ::set now [symbology::picture::ground $kind $id]
    ::set ground [expr {[dict get $now usual] ? $short : [dict get $now text]}]
    foreach p {day dusk night} {
        $c.palette.pick.$p configure -takefocus [expr {$p eq [symbology::state::get palette]}]
    }
}

proc symbology::drawing::GroundPicked {} {
    variable frame
    ::set i [$frame.view.controls.ground.pick current]
    if {$i < 0} return
    if {$i == 0} {
        symbology::picture::pick usual
    } else {
        symbology::picture::pick [dict get [lindex [symbology::ground list] $i-1] token]
    }
}

# At 900 px and wider, the controls are a column on the right.
proc symbology::drawing::Resize {w width} {
    variable frame
    if {$w ne "$frame.view"} return
    foreach part [list $w $w.main $w.controls] {
        ztk::class $part [expr {$width >= 860 ? "add" : "remove"}] wide
    }
}

# ---- the drawing -----------------------------------------------------------------------

proc symbology::drawing::Schedule {} {
    variable timer
    variable drawnat
    variable delay
    variable dirty 1
    if {$timer ne ""} return
    ::set wait [expr {$delay - ([clock milliseconds] - $drawnat)}]
    ::set timer [after [expr {max(0, min($wait, $delay))}] symbology::drawing::Tick]
}

proc symbology::drawing::Tick {} {
    variable timer {}
    variable frame
    variable dirty
    if {$dirty && [winfo viewable $frame]} Draw
}

proc symbology::drawing::Shown {} {
    variable dirty
    if {$dirty} Schedule
}

proc symbology::drawing::Draw {} {
    variable frame
    variable photo
    variable last
    variable drawnat [clock milliseconds]
    variable dirty 0
    lassign [symbology::picture::target] kind id
    if {$kind ni {symbol linestyle pattern} || $id eq ""} return
    ::set palette [symbology::state::get palette]
    ::set token [dict get [symbology::picture::ground $kind $id] token]
    ::set last [symbology::picture::draw $photo $kind $id [values $kind] $palette $token]
    dict set last id $id
    dict set last kind $kind
    dict set last palette $palette
    dict set last ground $token
    ::set m $frame.view.main
    ::set note [string trim "[dict get $last note] [dict get $last hint]"]
    if {[dict get $last ok]} {
        symbology::well::show $m.well $photo [engine::hex $token $palette] \
            -outline [expr {$kind in {symbol pattern}}] -look [dict get $last extent] \
            -pivot [dict get $last pivot]
        ztk::accessible $m.well.c -name "$id at scale [dict get $last params scale], $palette palette, [symbology::picture::over $token]"
        $m.facts configure -text [Facts $kind $id $last]
    } else {
        ::set note ""
        symbology::well::message $m.well [dict get $last error]
        $m.facts configure -text ""
    }
    ztk::class $m.note [expr {$note eq "" ? "add" : "remove"}] gone
    $m.note configure -text $note
}

# The size of the drawing, in mm at its true size and in px as it is drawn.
proc symbology::drawing::Facts {kind id d} {
    ::set item [engine::item $kind $id]
    ::set p [dict get $d params]
    ::set scale [dict get $p scale]
    ::set ppm [dict get $item px_per_mm]
    switch -- $kind {
        symbol {
            lassign [dict get $item bounds] x0 y0 x1 y1
            ::set text [format "%.1f x %.1f mm, %d x %d px at scale %s. The extent about the anchor point is %s to %s mm across and %s to %s mm down." \
                [expr {$x1 - $x0}] [expr {$y1 - $y0}] \
                [expr {round(($x1 - $x0) * $ppm * $scale)}] \
                [expr {round(($y1 - $y0) * $ppm * $scale)}] $scale $x0 $x1 $y0 $y1]
        }
        linestyle {
            ::set text "The line is [dict get $p length] px long at an angle of [dict get $p angle] degrees, in a picture of [join [dict get $d size] { x }] px."
        }
        pattern {
            lassign [dict get $item cell] w h
            ::set text [format "The cell is %s x %s mm, %d x %d px at scale %s." $w $h \
                [expr {round($w * $ppm * $scale)}] [expr {round($h * $ppm * $scale)}] $scale]
        }
    }
    ::set g [symbology::picture::ground $kind $id]
    if {[dict get $g usual]} {
        append text " Ground: [string tolower [string range [dict get $g text] 7 end]]."
    }
    if {[dict get $d palette] ne "day"} {
        append text " The [dict get $d palette] colours are dark by S-52 design."
    }
    return $text
}
