# The Grounds page of the detail: the selected item over each of the six
# grounds, and a large picture over the chosen ground.
#
#   symbology::groundpage::mount FRAME   ;# makes the page in FRAME
#   symbology::groundpage::shown         ;# the last large result of picture::draw
#
# The first choice is "Usual", the ground of ground.json. The six tiles and
# "Usual" are one group of radio buttons: one tab stop, and the arrow keys
# move the choice. The large picture has each parameter of the Drawing page.
# A tile has the same parameters, with a scale that fits the tile and with a
# straight line.

namespace eval symbology::groundpage {
    variable frame {}
    variable choice usual
    variable photo {}
    # Token -> the photo of the tile.
    variable tiles {}
    # The photo of a drawing before the crop.
    variable raw {}
    variable last {}
    variable timer {}
    variable dirty 1
    # The size of the picture of a tile, in CSS px.
    variable tw 100
    variable th 72
}

proc symbology::groundpage::mount {f} {
    variable frame $f
    variable photo [image create photo]
    variable raw [image create photo]
    variable tiles

    frame $f.view -borderwidth 0
    ztk::class $f.view add dpage
    symbology::picture::None $f

    ttk::radiobutton $f.view.usual -text "Usual" -style Toolbutton \
        -variable symbology::groundpage::choice -value usual \
        -command {symbology::picture::pick usual}
    ztk::class $f.view.usual add usual
    ztk::class $f.view.usual add segmented

    frame $f.view.tiles -borderwidth 0
    ztk::class $f.view.tiles add tiles
    ztk::accessible $f.view.tiles -role radiogroup -name "Ground under the item"
    foreach g [symbology::ground list] {
        set t [dict get $g token]
        dict set tiles $t [image create photo]
        ttk::radiobutton $f.view.tiles.g$t -style Toolbutton -compound top \
            -image [dict get $tiles $t] -text [Caption $g] \
            -variable symbology::groundpage::choice -value $t \
            -command [list symbology::picture::pick $t]
        ztk::class $f.view.tiles.g$t add ground
        ztk::class $f.view.tiles.g$t add segmented
        ztk::accessible $f.view.tiles.g$t -name [symbology::ground label $t]
    }
    foreach w [Buttons] {
        foreach {key dir} {Left -1 Up -1 Right 1 Down 1} {
            bind $w <Key-$key> "[list symbology::groundpage::Move $dir]; break"
        }
    }

    frame $f.view.main -borderwidth 0
    ztk::class $f.view.main add dmain
    symbology::well::create $f.view.main.well
    ttk::label $f.view.main.note -text "" -anchor w -justify left
    ztk::class $f.view.main.note add caution
    ztk::accessible $f.view.main.note -role status
    ttk::label $f.view.main.facts -text "" -anchor w -justify left
    ztk::class $f.view.main.facts add facts

    bind $f.view.main <Configure> [list symbology::picture::Wrap %W %w]
    bind $f <Map> symbology::groundpage::Shown
    foreach key {tab item palette ground scheme} {
        symbology::state::on $key symbology::groundpage::StateChanged
    }
    symbology::drawing::on symbology::groundpage::Schedule
    pack forget $f.empty
    pack $f.view -fill both -expand 1
    Sync
}

# The name and the token of a ground on two short lines.
proc symbology::groundpage::Caption {g} {
    set name [dict get $g name]
    if {[regexp {^(.*) (water)$} $name -> first last]} {
        return "$first\n$last ([dict get $g token])"
    }
    return "$name\n([dict get $g token])"
}

proc symbology::groundpage::Buttons {} {
    variable frame
    return [list $frame.view.usual {*}[winfo children $frame.view.tiles]]
}

proc symbology::groundpage::shown {} {
    variable last
    return $last
}

proc symbology::groundpage::StateChanged {key value} Sync

proc symbology::groundpage::Sync {} {
    variable frame
    variable choice
    lassign [symbology::picture::target] kind id
    if {$kind ni {symbol linestyle pattern} || $id eq ""} {
        symbology::picture::Page $frame 0
        return
    }
    symbology::picture::Page $frame 1
    set choice [symbology::state::get ground]
    set usual [symbology::picture::usual $kind $id]
    $frame.view.usual configure -text [dict get $usual text]
    foreach w [Buttons] {
        $w configure -takefocus [expr {[$w cget -value] eq $choice}]
    }
    foreach g [symbology::ground list] {
        set t [dict get $g token]
        ztk::class $frame.view.tiles.g$t \
            [expr {$t eq [dict get $usual token] ? "add" : "remove"}] isusual
    }
    Schedule
}

# The arrow keys: the choice and the focus go to the next button.
proc symbology::groundpage::Move {dir} {
    set all [Buttons]
    set values [lmap w $all {$w cget -value}]
    set i [lsearch -exact $values [symbology::state::get ground]]
    set i [expr {($i + $dir + [llength $all]) % [llength $all]}]
    symbology::picture::pick [lindex $values $i]
    focus [lindex $all $i]
}

# ---- the drawing -----------------------------------------------------------------

proc symbology::groundpage::Schedule {} {
    variable timer
    variable dirty 1
    if {$timer ne ""} return
    set timer [after 0 symbology::groundpage::Tick]
}

proc symbology::groundpage::Tick {} {
    variable timer {}
    variable frame
    variable dirty
    if {$dirty && [winfo viewable $frame]} Draw
}

proc symbology::groundpage::Shown {} {
    variable dirty
    if {$dirty} Schedule
}

proc symbology::groundpage::Draw {} {
    variable frame
    variable photo
    variable tiles
    variable last
    variable dirty 0
    lassign [symbology::picture::target] kind id
    if {$kind ni {symbol linestyle pattern} || $id eq ""} return
    set palette [symbology::state::get palette]
    set params [symbology::drawing::values $kind]
    dict for {token tile} $tiles {Tile $tile $kind $id $params $palette $token}

    set g [symbology::picture::ground $kind $id]
    set token [dict get $g token]
    # The box of a symbol has no use here: the well has the same fill.
    if {$kind eq "symbol"} {dict set params box 64}
    set last [symbology::picture::draw $photo $kind $id $params $palette $token]
    foreach {k v} [list id $id kind $kind palette $palette ground $token] {dict set last $k $v}
    set m $frame.view.main
    set note [dict get $last note]
    if {$kind eq "pattern"} {set note [string trim "$note [dict get $last hint]"]}
    if {[dict get $last ok]} {
        # A symbol has its own extent, so its box and the empty part of the
        # picture do not make the well scroll.
        symbology::well::show $m.well $photo [engine::hex $token $palette] \
            -area [expr {$kind eq "symbol" ? [dict get $last extent] : ""}] \
            -pivot [dict get $last pivot]
        set over [symbology::picture::over $token]
        ztk::accessible $m.well.c -name "$id at scale [dict get $last params scale], $palette palette, $over"
        set text "$id $over ($token), [engine::hex $token $palette] in the $palette palette."
        if {[dict get $g usual]} {append text " [dict get $g text]."}
        $m.facts configure -text $text
    } else {
        set note ""
        symbology::well::message $m.well [dict get $last error]
        $m.facts configure -text ""
    }
    ztk::class $m.note [expr {$note eq "" ? "add" : "remove"}] gone
    $m.note configure -text $note
}

# The picture of one tile. The tile shows the part of the drawing about its
# middle, on the fill of the ground.
proc symbology::groundpage::Tile {tile kind id params palette token} {
    variable raw
    variable tw
    variable th
    set item [engine::item $kind $id]
    set fill [engine::hex $token $palette]
    set cx 0
    set cy 0
    if {$item ne ""} {
        set scale [dict get $params scale]
        switch -- $kind {
            symbol {
                # The scale that fits the turned drawing, on the step or not.
                lassign [symbology::params extent [dict replace $params scale 1] $item] x0 y0 x1 y1
                set fit [expr {min(($tw - 16) / max($x1 - $x0, 0.1), ($th - 16) / max($y1 - $y0, 0.1))}]
                set k [Step $kind [expr {min($scale, $fit)}]]
                set params [dict replace $params scale $k box 64]
                lassign [symbology::params extent $params $item] x0 y0 x1 y1
                set cx [expr {($x0 + $x1) / 2}]
                set cy [expr {($y0 + $y1) / 2}]
            }
            linestyle {
                set params [dict replace $params scale [expr {min($scale, 1.5)}] curve 0 length 300]
            }
            pattern {
                set cell [expr {[tcl::mathfunc::max {*}[dict get $item cell]] * [dict get $item px_per_mm]}]
                set params [dict replace $params box [expr {8 * int(ceil($tw / 8.0))}] \
                    scale [Step $kind [expr {min($scale, 1.4 * $th / $cell)}]]]
            }
        }
    }
    set d [symbology::picture::draw $raw $kind $id $params $palette $token]
    set r [expr {[dict get $d ok] ? [dict get $d params ratio] : 1}]
    set w [expr {round($tw * $r)}]
    set h [expr {round($th * $r)}]
    $tile configure -width $w -height $h -density $r
    $tile blank
    $tile put $fill -to 0 0 $w $h
    if {![dict get $d ok]} return
    # The part of the picture that the tile shows, in device px.
    # The size of a photo is in CSS px, and "copy" takes device px.
    set iw [expr {[image width $raw] * $r}]
    set ih [expr {[image height $raw] * $r}]
    set x [expr {round($iw / 2.0 + $cx * $r - $w / 2.0)}]
    set y [expr {round($ih / 2.0 + $cy * $r - $h / 2.0)}]
    set sx [expr {max(0, $x)}]
    set sy [expr {max(0, $y)}]
    set ex [expr {min($iw, $x + $w)}]
    set ey [expr {min($ih, $y + $h)}]
    if {$ex <= $sx || $ey <= $sy} return
    $tile copy $raw -from $sx $sy $ex $ey -to [expr {$sx - $x}] [expr {$sy - $y}]
}

# A scale on its step, at most V.
proc symbology::groundpage::Step {kind v} {
    return [symbology::params::Below $kind scale $v]
}
