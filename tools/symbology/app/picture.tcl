# The picture of one item over its ground, and the well that shows it.
#
#   symbology::picture::target                     ;# {KIND ID}: the item of the state
#   symbology::picture::ground KIND ID             ;# {token T text X usual 0|1}
#   symbology::picture::usual KIND ID              ;# the default of ground.json
#   symbology::picture::token KIND ID              ;# its token only, from a dict
#   symbology::picture::pick CHOICE                ;# usual or a token; saved
#   symbology::picture::draw PHOTO KIND ID PARAMS PALETTE TOKEN
#   symbology::picture::over TOKEN                 ;# "over deep water", for a sentence
#
#   symbology::well::create PATH
#   symbology::well::show PATH PHOTO FILL ?-outline B? ?-area BOX? ?-look BOX?
#       ?-pivot {X Y X0 Y0 X1 Y1}?
#   symbology::well::message PATH TEXT
#
# "draw" gives a dict: ok (1 when the photo has the picture), params and size
# (what the engine drew), extent (the place of a symbol with its pivot in the
# picture, a BOX), note (the reason when that is not what the user
# asked), hint (a text about the box: a symbol that is larger, or a
# box between the symbols of a pattern), error (the message when ok is 0),
# and bytes (the PNG). It never
# gives an empty picture with no message.
#
# The colours of a picture come from the engine: the item and its ground in
# the S-52 palette. The light and dark theme of the app has no effect on
# them. The fill of the well is the same ground, so the picture has no edge
# in it, and the frame of the well shows on each theme.
#
# A BOX is {X0 Y0 X1 Y1} in CSS px from the middle of the picture. "-outline
# 1" marks the edge of the picture with a dotted line of the app. "-area" is
# the part of the picture that the well holds, or "" for each part. When the
# well scrolls, it starts at the middle of the "-look" box. "-pivot" is the
# place of the pivot and the box of the drawing: the marks of the pivot are
# around that box.

namespace eval symbology::picture {
    # The items of ground.json, read at the first use, and 1 when the file
    # was read.
    variable table {}
    variable read 0
    # 1 when this build has a ground table.
    variable found 0
}

namespace eval symbology::well {
    # PATH -> the area and the look box of the picture.
    variable data {}
}

# ---- the item and its ground ---------------------------------------------------

proc symbology::picture::target {} {
    set tab [symbology::state::get tab]
    set kind [lindex [dict get $symbology::shell::tabs $tab] 1]
    return [list $kind [symbology::state::get item]]
}

proc symbology::picture::Table {} {
    variable table
    variable read
    variable found
    if {!$read} {
        set read 1
        set config [app::config]
        if {[dict exists $config ground] && [dict get $config ground] ne ""} {
            if {[catch {
                set table [dict get [app::json decode [app::read [dict get $config ground]]] items]
                set found 1
            } msg]} {
                lappend symbology::errors "the ground table: $msg"
                set table {}
            }
        }
    }
    return $table
}

proc symbology::picture::usual {kind id} {
    variable found
    set d [symbology::ground default $kind $id [Table]]
    if {!$found} {dict set d text "Usual: deep water (no ground table in this build)"}
    return $d
}

# The token alone. The grid asks for each of its items, so it is one look in a
# dict and no walk through the table.
proc symbology::picture::token {kind id} {
    variable tokens
    if {![info exists tokens]} {
        set tokens {}
        foreach e [Table] {
            dict set tokens [dict get $e kind],[dict get $e id] [dict get $e ground]
        }
    }
    if {[dict exists $tokens $kind,$id]} {return [dict get $tokens $kind,$id]}
    return DEPDW
}

proc symbology::picture::ground {kind id} {
    set choice [symbology::state::get ground]
    if {$choice eq "usual" || $choice eq ""} {
        set d [usual $kind $id]
        return [dict create token [dict get $d token] text [dict get $d text] usual 1]
    }
    return [dict create token $choice text [symbology::ground label $choice] usual 0]
}

# The choice stays for each item and for the next start, until the user
# picks "usual".
proc symbology::picture::pick {choice} {
    if {$choice ne "usual"} {symbology::ground name $choice}
    symbology::state::set ground $choice
    app::prefs set ground.choice $choice
    return $choice
}

# One step through usual and the six grounds (F4 and Shift+F4).
proc symbology::picture::Step {dir} {
    set all [list usual {*}[lmap g [symbology::ground list] {dict get $g token}]]
    set i [lsearch -exact $all [symbology::state::get ground]]
    pick [lindex $all [expr {($i + $dir + [llength $all]) % [llength $all]}]]
    lassign [target] kind id
    ztk::announce "Ground: [dict get [ground $kind $id] text]"
}

# The start: a ground in the link wins, then the saved choice.
proc symbology::picture::Start {} {
    if {[symbology::state::get ground] eq "usual"} {
        set saved [app::prefs get ground.choice usual]
        if {$saved ne "usual" && ![catch {symbology::ground name $saved}]} {
            symbology::state::set ground $saved
        }
    }
    set used {}
    foreach row [ztk::shortcut list] {lappend used [lindex $row 0]}
    if {"ground-next" ni $used} {
        ztk::shortcut add ground-next F4 -label "Next ground" \
            -command {symbology::picture::Step 1}
        ztk::shortcut add ground-prev Shift+F4 -label "Previous ground" \
            -command {symbology::picture::Step -1}
    }
}

proc symbology::picture::over {token} {
    return "over [string tolower [symbology::ground name $token]]"
}

# ---- the drawing ----------------------------------------------------------------

# The options of engine::png for parameters that "fit" gave.
proc symbology::picture::Options {kind p size palette token} {
    set o [list -palette $palette -ground $token -size $size \
        -ratio [dict get $p ratio] -scale [dict get $p scale]]
    switch -- $kind {
        symbol {
            # The well draws the pivot, around the symbol and not on it.
            lappend o -rotation [dict get $p rotation] -pivot 0 \
                -bbox [dict get $p extent]
        }
        linestyle {
            lappend o -length [dict get $p length] -angle [dict get $p angle] \
                -curve [dict get $p curve]
        }
        pattern {
            lappend o -phase [list [dict get $p phasex] [dict get $p phasey]]
        }
    }
    return $o
}

proc symbology::picture::draw {photo kind id params palette token} {
    set out [dict create ok 0 params $params size {0 0} extent {} pivot {} note {} hint {} error {} bytes {}]
    set item [engine::item $kind $id]
    if {$item eq ""} {
        set noun [dict get {symbol symbol linestyle {line style} pattern pattern} $kind]
        dict set out error "No $noun $id."
        return $out
    }
    set f [symbology::params fit $kind $params $item]
    set p [dict get $f params]
    dict set out params $p
    dict set out size [dict get $f size]
    if {$kind eq "symbol"} {
        # The pen goes past the bounds, and the pivot cross has 4 px.
        set pad [expr {4 + 2 * [dict get $p scale]}]
        lassign [symbology::params extent $p $item 1] x0 y0 x1 y1
        dict set out extent [list [expr {$x0 - $pad}] [expr {$y0 - $pad}] \
            [expr {$x1 + $pad}] [expr {$y1 + $pad}]]
        if {[dict get $p pivot]} {
            dict set out pivot [concat [symbology::params pivot $p $item] [symbology::params extent $p $item]]
        }
    }
    dict set out note [dict get $f note]
    dict set out hint [dict get $f grown]
    if {[catch {
        symbology::timed engine::png $kind $id {*}[Options $kind $p [dict get $f size] $palette $token]
    } bytes]} {
        dict set out error "The picture of $id failed: $bytes."
        return $out
    }
    if {$bytes eq ""} {
        dict set out error "The engine gave no picture of $id."
        return $out
    }
    $photo configure -data $bytes -density [dict get $p ratio]
    dict set out bytes $bytes
    dict set out ok 1
    # A cell larger than the box can put the box between two symbols.
    if {$kind eq "pattern" && [Uniform $photo $item $p]} {
        dict set out hint "No symbol of this pattern is in the box now. Use a larger box, a smaller scale, or another phase."
    }
    return $out
}

# 1 when the picture of a pattern has one colour only: the ground.
proc symbology::picture::Uniform {photo item p} {
    set cell [tcl::mathfunc::max {*}[dict get $item cell]]
    if {$cell * [dict get $item px_per_mm] * [dict get $p scale] <= [dict get $p box]} {return 0}
    set rows [lsort -unique [$photo data]]
    return [expr {[llength $rows] == 1 && [llength [lsort -unique [lindex $rows 0]]] == 1}]
}

# ---- the well ----------------------------------------------------------------------

# A canvas in a frame, with scrollbars that show only when the picture is
# larger than the well. The canvas is a tab stop only then: the arrow keys
# scroll it.
proc symbology::well::create {path} {
    frame $path -borderwidth 1 -relief solid
    ztk::class $path add well
    canvas $path.c -highlightthickness 0 -borderwidth 0 -width 200 -height 120 \
        -xscrollcommand [list $path.x set] -yscrollcommand [list $path.y set]
    ztk::class $path.c add well
    ztk::accessible $path.c -role image
    ttk::scrollbar $path.x -orient horizontal -command [list $path.c xview] -takefocus 0
    ttk::scrollbar $path.y -orient vertical -command [list $path.c yview] -takefocus 0
    grid $path.c -row 0 -column 0 -sticky nsew
    grid $path.y -row 0 -column 1 -sticky ns
    grid $path.x -row 1 -column 0 -sticky ew
    grid remove $path.x $path.y
    grid rowconfigure $path 0 -weight 1
    grid columnconfigure $path 0 -weight 1
    foreach {key cmd} {Left {xview scroll -1} Right {xview scroll 1}
            Up {yview scroll -1} Down {yview scroll 1}} {
        bind $path.c <Key-$key> "$path.c $cmd units; break"
    }
    bind $path <Configure> [list symbology::well::Place $path]
    bind $path <Destroy> [list symbology::well::Forget $path %W]
    return $path
}

proc symbology::well::Forget {path w} {
    variable data
    if {$w eq $path} {dict unset data $path}
}

proc symbology::well::show {path photo fill args} {
    variable data
    set o [dict merge {-outline 0 -area {} -look {} -pivot {}} $args]
    dict set data $path $o
    $path.c delete all
    $path.c configure -background $fill
    $path.c create image 0 0 -image $photo -anchor center -tags picture
    # Black or white, the one with the larger contrast to the fill.
    set white [expr {[symbology::theme contrast $fill #ffffff] > [symbology::theme contrast $fill #000000]}]
    set ink [expr {$white ? "#ffffff" : "#000000"}]
    if {[dict get $o -outline]} {
        $path.c create rectangle 0 0 1 1 -outline $ink -dash {1 3} -width 1 -tags outline
    }
    if {[dict get $o -pivot] ne ""} {
        # Four arms outside of the drawing point at the pivot, and a small
        # dot is on it. The halo keeps them clear on each ground.
        foreach {tag color wide} [list halo [expr {$white ? "#000000" : "#ffffff"}] 4 arm $ink 1.5] {
            for {set i 0} {$i < 4} {incr i} {
                $path.c create line 0 0 1 1 -fill $color -width $wide -capstyle round -tags [list pivot $tag$i]
            }
        }
        $path.c create oval 0 0 1 1 -fill $ink -outline [expr {$white ? "#000000" : "#ffffff"}] -width 1 -tags {pivot dot}
    }
    Place $path
}

# A text in place of the picture, in the colours of the app. A screen
# reader says it.
proc symbology::well::message {path text} {
    set c [symbology::theme colors [app::theme]]
    $path.c delete all
    $path.c configure -background [dict get $c --surface]
    $path.c create text 0 0 -text $text -fill [dict get $c --fg] -justify center \
        -anchor center -tags message
    ztk::accessible $path.c -name $text
    ztk::announce $text
    Place $path
}

# The box that holds the boxes A and B.
proc symbology::well::Union {a b} {
    lassign $a ax0 ay0 ax1 ay1
    lassign $b bx0 by0 bx1 by1
    return [list [expr {min($ax0, $bx0)}] [expr {min($ay0, $by0)}] [expr {max($ax1, $bx1)}] [expr {max($ay1, $by1)}]]
}

# The area of the picture goes to the middle of the well. An area larger
# than the well gets scrollbars.
proc symbology::well::Place {path} {
    variable data
    set c $path.c
    # The room with no scrollbar: the size of the frame less its border.
    set w [expr {[winfo width $path] - 2}]
    set h [expr {[winfo height $path] - 2}]
    if {$w < 8 || $h < 8} return
    if {![llength [$c find withtag picture]]} {
        grid remove $path.x $path.y
        $c itemconfigure message -width [expr {max(60, $w - 32)}]
        $c coords message [expr {$w / 2}] [expr {$h / 2}]
        $c configure -scrollregion [list 0 0 $w $h] -takefocus 0
        return
    }
    set o [dict get $data $path]
    set img [$c itemcget picture -image]
    # The size of a photo is in CSS px: ztk has divided by its density.
    set iw [expr {double([image width $img])}]
    set ih [expr {double([image height $img])}]
    set area [dict get $o -area]
    if {$area eq ""} {
        set area [list [expr {-$iw / 2}] [expr {-$ih / 2}] [expr {$iw / 2}] [expr {$ih / 2}]]
    }
    set look [dict get $o -look]
    if {$look eq ""} {set look $area}
    # The marks of the pivot are a part of the area too: their gap, their
    # length, and the halo.
    set gap 6
    set long 18
    if {[dict get $o -pivot] ne ""} {
        lassign [dict get $o -pivot] pvx pvy ex0 ey0 ex1 ey1
        set reach [expr {$gap + $long + 3}]
        set marks [list [expr {min($ex0, $pvx) - $reach}] [expr {min($ey0, $pvy) - $reach}] \
            [expr {max($ex1, $pvx) + $reach}] [expr {max($ey1, $pvy) + $reach}]]
        set area [Union $area $marks]
        set look [Union $look $marks]
    }
    lassign $area ax0 ay0 ax1 ay1
    set aw [expr {$ax1 - $ax0}]
    set ah [expr {$ay1 - $ay0}]
    set bar 14
    set sx [expr {$aw > $w + 0.5}]
    set sy [expr {$ah > $h - ($sx ? $bar : 0) + 0.5}]
    set sx [expr {$aw > $w - ($sy ? $bar : 0) + 0.5}]
    if {$sx} {grid $path.x} else {grid remove $path.x}
    if {$sy} {grid $path.y} else {grid remove $path.y}
    set vw [expr {$w - ($sy ? $bar : 0)}]
    set vh [expr {$h - ($sx ? $bar : 0)}]
    set rw [expr {max($aw, $vw)}]
    set rh [expr {max($ah, $vh)}]
    # The middle of the picture on the canvas. Its corner is on a whole
    # pixel, so that the picture stays sharp.
    set px [expr {round(($rw - $aw) / 2 - $ax0 - $iw / 2) + $iw / 2}]
    set py [expr {round(($rh - $ah) / 2 - $ay0 - $ih / 2) + $ih / 2}]
    $c coords picture $px $py
    if {[llength [$c find withtag outline]]} {
        $c coords outline [expr {$px - $iw / 2 - 0.5}] [expr {$py - $ih / 2 - 0.5}] \
            [expr {$px + $iw / 2 + 0.5}] [expr {$py + $ih / 2 + 0.5}]
    }
    if {[dict get $o -pivot] ne ""} {
        set x [expr {$px + $pvx}]
        set y [expr {$py + $pvy}]
        set l [expr {$px + min($ex0, $pvx) - $gap}]
        set r [expr {$px + max($ex1, $pvx) + $gap}]
        set u [expr {$py + min($ey0, $pvy) - $gap}]
        set d [expr {$py + max($ey1, $pvy) + $gap}]
        foreach i {0 1 2 3} box [list [list [expr {$l - $long}] $y $l $y] [list $r $y [expr {$r + $long}] $y] \
                [list $x [expr {$u - $long}] $x $u] [list $x $d $x [expr {$d + $long}]]] {
            foreach tag {halo arm} {$c coords $tag$i {*}$box}
        }
        $c coords dot [expr {$x - 1.5}] [expr {$y - 1.5}] [expr {$x + 1.5}] [expr {$y + 1.5}]
    }
    set scrolls [expr {$sx || $sy}]
    $c configure -scrollregion [list 0 0 $rw $rh] -takefocus $scrolls
    lassign $look lx0 ly0 lx1 ly1
    set x [expr {$px + ($lx0 + $lx1) / 2 - $vw / 2.0}]
    set y [expr {$py + ($ly0 + $ly1) / 2 - $vh / 2.0}]
    $c xview moveto [expr {$sx ? max(0, $x / $rw) : 0}]
    $c yview moveto [expr {$sy ? max(0, $y / $rh) : 0}]
    ztk::accessible $c -description [expr {$scrolls ?
        "The picture is larger than its box. The arrow keys scroll it." : ""}]
}

# The texts below a well wrap at its width.
proc symbology::picture::Wrap {main width} {
    $main.note configure -wraplength [expr {max(80, $width - 24)}]
    $main.facts configure -wraplength [expr {max(80, $width - 4)}]
}

# ---- a page with no item ---------------------------------------------------------

# The calm line of a page, in FRAME.view.
proc symbology::picture::None {frame} {
    set w $frame.view.none
    frame $w -borderwidth 0
    ztk::class $w add none
    ttk::label $w.note -text "" -anchor center -justify center -wraplength 420
    ztk::class $w.note add note
    pack $w.note -expand 1 -padx 24 -pady 24
}

# With ON 1, the parts of the page show. With 0, the line of the shell for
# this page shows alone.
proc symbology::picture::Page {frame on} {
    foreach w [winfo children $frame.view] {
        set shows [expr {($w eq "$frame.view.none") != $on}]
        ztk::class $w [expr {$shows ? "remove" : "add"}] gone
    }
    if {!$on} {$frame.view.none.note configure -text [$frame.empty.note cget -text]}
}
