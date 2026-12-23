# The colour tokens: the table of the browse pane and the detail of one
# token.
#
#   symbology::colours::create PATH ?-palette day|dusk|night? ?-command CMD?
#   symbology::colours::items PATH LIST     ;# the dicts of engine::list color
#   symbology::colours::select PATH TOKEN
#   symbology::colours::selection PATH
#   symbology::colours::palette PATH ?P?    ;# the palette of the swatches and values
#   symbology::colours::filter PATH ?IDS?   ;# the visible rows in the order of IDS
#   symbology::colours::focus PATH
#
#   symbology::token::create PATH           ;# the detail of one token
#   symbology::token::show PATH ITEM GROUND ;# two dicts of engine::list color
#   symbology::token::palette PATH P        ;# marks the card of the palette
#
# The table is a ttk::treeview with the commands of the grid (grid.tcl).
# The columns are the swatch, the token, the description, the hex, and the
# RGB. The heading row stays in place while the rows scroll. The table is
# one tab stop. The selection follows the focus. CMD gets "select TOKEN"
# 150 ms after the last move or at Space, "open TOKEN" at Enter or at a
# double click, and "copy TOKEN" at Primary+C. Letters and digits are the
# type-ahead.
#
# The detail shows the token in the three palettes side by side: the
# swatch, the hex on a button that copies it, the RGB, and the contrast
# ratio to deep water (DEPDW) of the same palette.
#
# Each swatch has two lines around it, one of the chrome and one of 25%
# black or white, so a dark swatch shows its edge on dark chrome.

namespace eval symbology::colours {
    # The state of each table, with the keys "PATH,NAME", and the photo of
    # each swatch, with the keys "PATH,TOKEN".
    variable S
    variable T
    array set S {}
    array set T {}
    variable delay 150
    variable typeahead 700
    # The size of a swatch in the table, in px.
    variable swatch {40 18}
    variable styled 0
}

proc symbology::colours::create {path args} {
    variable S
    set o [dict create -palette day -command {}]
    foreach {k v} $args {
        if {![dict exists $o $k]} {error "bad option \"$k\": must be -command or -palette"}
        dict set o $k $v
    }
    CheckPalette [dict get $o -palette]
    Style
    ttk::treeview $path -columns {token desc hex rgb} -selectmode browse -takefocus 1
    ztk::class $path add tokens
    ztk::accessible $path -name "Colours"
    $path heading #0 -text "" -anchor w
    $path column #0 -width 64 -minwidth 64 -stretch 0
    foreach {col text width stretch} {
        token Token 72 0 desc Description 160 1 hex Hex 76 0 rgb RGB 104 0
    } {
        $path heading $col -text $text -anchor w
        $path column $col -width $width -minwidth 40 -stretch $stretch -anchor w
    }
    foreach {k v} [list palette [dict get $o -palette] command [dict get $o -command] \
            ids {} order {} pending "" known "" typed "" typedAt 0 colours {}] {
        set S($path,$k) $v
    }
    bind $path <<TreeviewSelect>> [list symbology::colours::Moved $path]
    bind $path <Key> [list symbology::colours::Press $path %K %A %s]
    bind $path <Double-ButtonPress-1> [list symbology::colours::Open $path]
    bind $path <Configure> [list symbology::colours::Fit $path %w]
    bind $path <Destroy> [list symbology::colours::Destroyed $path %W]
    return $path
}

proc symbology::colours::Destroyed {path w} {
    variable S
    variable T
    if {$w ne $path || ![info exists S($path,ids)]} return
    after cancel $S($path,pending)
    foreach {k img} [array get T $path,*] {image delete $img}
    array unset T $path,*
    array unset S $path,*
}

proc symbology::colours::Check {path} {
    variable S
    if {![info exists S($path,ids)]} {error "\"$path\" is not a colour table"}
}

proc symbology::colours::CheckPalette {p} {
    if {$p ni {day dusk night}} {
        error "bad palette \"$p\": must be day, dusk, or night"
    }
}

# Under 420 px the RGB column hides, so the description keeps its space.
proc symbology::colours::Fit {path width} {
    set want [expr {$width < 420 ? {token desc hex} : {token desc hex rgb}}]
    if {[$path cget -displaycolumns] ne $want} {$path configure -displaycolumns $want}
}

proc symbology::colours::items {path list} {
    variable S
    variable T
    variable swatch
    Check $path
    $path delete [$path children {}]
    foreach {k img} [array get T $path,*] {image delete $img}
    array unset T $path,*
    set ids {}
    set S($path,colours) {}
    lassign $swatch w h
    foreach d $list {
        set id [dict get $d id]
        lappend ids $id
        dict set S($path,colours) $id $d
        set T($path,$id) [image create photo -width $w -height $h]
        $path insert {} end -id $id -image $T($path,$id)
    }
    set S($path,ids) $ids
    set S($path,order) $ids
    Values $path
    if {[llength $ids]} {Pick $path [lindex $ids 0]}
    return
}

# The RGB text of a hex: "201, 237, 252".
proc symbology::colours::rgb {hex} {
    scan [string trimleft $hex #] %2x%2x%2x r g b
    return "$r, $g, $b"
}

# The swatches and the values of the rows in the current palette.
proc symbology::colours::Values {path} {
    variable S
    variable T
    variable swatch
    lassign $swatch w h
    lassign [edges] outer inner
    dict for {id d} $S($path,colours) {
        set hex [dict get $d $S($path,palette)]
        set img $T($path,$id)
        $img put $outer -to 0 0 $w $h
        $img put [mix $hex $inner] -to 1 1 [expr {$w - 1}] [expr {$h - 1}]
        $img put $hex -to 2 2 [expr {$w - 2}] [expr {$h - 2}]
        $path item $id -values [list $id [symbology::text describe [dict get $d description]] \
            $hex [rgb $hex]]
    }
}

# The colours of the two lines around a swatch: the line of the chrome,
# and black or white for the inner line.
proc symbology::colours::edges {} {
    set scheme [ztk::style scheme]
    return [list [dict get [symbology::theme colors $scheme] --line-strong] \
        [expr {$scheme eq "dark" ? 255 : 0}]]
}

# 75% of the colour HEX and 25% of the grey TO.
proc symbology::colours::mix {hex to} {
    scan [string trimleft $hex #] %2x%2x%2x r g b
    set out #
    foreach v [list $r $g $b] {
        append out [format %02x [expr {int(round($v * 0.75 + $to * 0.25))}]]
    }
    return $out
}

proc symbology::colours::select {path id} {
    variable S
    Check $path
    if {$id ni $S($path,order)} {error "no visible item \"$id\" in $path"}
    after cancel $S($path,pending)
    set S($path,pending) ""
    Pick $path $id
    return
}

# Selects a row with no "select" to CMD. The event of the selection comes
# later, so "known" keeps the token that CMD has or gets.
proc symbology::colours::Pick {path id} {
    variable S
    set S($path,known) $id
    $path selection set [list $id]
    $path focus $id
    $path see $id
}

proc symbology::colours::selection {path} {
    Check $path
    return [lindex [$path selection] 0]
}

proc symbology::colours::palette {path args} {
    variable S
    Check $path
    if {![llength $args]} {return $S($path,palette)}
    set p [lindex $args 0]
    CheckPalette $p
    if {$p eq $S($path,palette)} return
    set S($path,palette) $p
    Values $path
    return
}

proc symbology::colours::filter {path args} {
    variable S
    Check $path
    if {[llength $args]} {
        set keep {}
        foreach id [lindex $args 0] {
            if {$id in $S($path,ids) && $id ni $keep} {lappend keep $id}
        }
    } else {
        set keep $S($path,ids)
    }
    set S($path,order) $keep
    $path detach [$path children {}]
    foreach id $keep {$path move $id {} end}
    # The focus row stays when it is visible. Else the focus goes to the
    # first visible row, and the selection stays.
    if {[llength $keep]} {
        if {[$path focus] ni $keep} {$path focus [lindex $keep 0]}
        $path see [$path focus]
    }
    return
}

proc symbology::colours::focus {path} {
    variable S
    Check $path
    if {![llength $S($path,order)]} {return 0}
    ::focus $path
    return 1
}

# ---- the keys and the mouse ------------------------------------------------

proc symbology::colours::Call {path args} {
    variable S
    if {$S($path,command) ne ""} {uplevel #0 [list {*}$S($path,command) {*}$args]}
}

# A new selection, from a key or from the event of a click.
proc symbology::colours::Moved {path} {
    variable S
    variable delay
    set id [selection $path]
    if {$id eq "" || $id eq $S($path,known)} return
    set S($path,known) $id
    after cancel $S($path,pending)
    set S($path,pending) [after $delay [list symbology::colours::Flush $path]]
}

# Gives a pending "select" to CMD now.
proc symbology::colours::Flush {path} {
    variable S
    if {![info exists S($path,pending)] || $S($path,pending) eq ""} return
    after cancel $S($path,pending)
    set S($path,pending) ""
    Call $path select [selection $path]
}

proc symbology::colours::Go {path index} {
    variable S
    set n [llength $S($path,order)]
    if {!$n} return
    set id [lindex $S($path,order) [expr {max(0, min($index, $n - 1))}]]
    if {$id eq [selection $path] && $id eq [$path focus]} return
    $path selection set [list $id]
    $path focus $id
    $path see $id
    Moved $path
}

proc symbology::colours::Open {path} {
    set id [$path focus]
    if {$id eq ""} return
    if {$id ne [selection $path]} {
        Go $path [lsearch -exact $symbology::colours::S($path,order) $id]
    }
    Flush $path
    Call $path open $id
}

# The rows in view.
proc symbology::colours::Rows {path} {
    lassign [$path bbox [$path focus]] x y w h
    if {$h eq "" || $h <= 0} {return 10}
    return [expr {max(1, [winfo height $path] / $h - 2)}]
}

proc symbology::colours::Press {path keysym char state} {
    variable S
    set n [llength $S($path,order)]
    if {!$n} return
    # Alt with a key belongs to the window, such as Alt+Left. Alt is Mod1
    # (8), or Option (16) on macOS.
    if {$state & ([tk windowingsystem] eq "aqua" ? 16 : 8)} return
    set i [lsearch -exact $S($path,order) [$path focus]]
    set primary [expr {($state & 4) || ([tk windowingsystem] eq "aqua" && ($state & 8))}]
    switch -- $keysym {
        Up {Go $path [expr {$i - 1}]}
        Down {Go $path [expr {$i + 1}]}
        Home {Go $path 0}
        End {Go $path [expr {$n - 1}]}
        Prior {Go $path [expr {$i - [Rows $path]}]}
        Next {Go $path [expr {$i + [Rows $path]}]}
        Return - KP_Enter {Open $path}
        space {Flush $path}
        default {
            if {$primary && $keysym in {c C}} {
                Call $path copy [$path focus]
            } elseif {($state & 12) == 0 && [string length $char] == 1 && [string is alnum $char]} {
                TypeAhead $path $char
            } else {
                return
            }
        }
    }
    return -code break
}

# The next visible token that starts with the typed text, as in the grid.
proc symbology::colours::TypeAhead {path char} {
    variable S
    variable typeahead
    set now [clock milliseconds]
    if {$now - $S($path,typedAt) > $typeahead} {set S($path,typed) ""}
    set S($path,typedAt) $now
    append S($path,typed) $char
    set text $S($path,typed)
    set n [llength $S($path,order)]
    set i [lsearch -exact $S($path,order) [$path focus]]
    set from [expr {[string length $text] == 1 ? $i + 1 : $i}]
    for {set k 0} {$k < $n} {incr k} {
        set j [expr {($from + $k) % $n}]
        if {[string equal -nocase -length [string length $text] $text [lindex $S($path,order) $j]]} {
            Go $path $j
            return
        }
    }
}

proc symbology::colours::SchemeChanged {} {
    variable S
    foreach k [array names S *,palette] {Values [string range $k 0 end-8]}
}

proc symbology::colours::Style {} {
    variable styled
    if {$styled} return
    set styled 1
    ztk::style add {
        Treeview.tokens { border: 0px solid transparent; background-color: var(--bg); }
        Treeview.tokens::item { font-variant-numeric: tabular-nums; }
        Treeview.tokens:focus { outline: 2px solid var(--focus-ring); outline-offset: -2px; }
    }
    bind all <<SchemeChanged>> {+symbology::colours::SchemeChanged}
}

# ---- the detail of a token ---------------------------------------------------

namespace eval symbology::token {
    variable shown {}
    variable styled 0
}

proc symbology::token::create {path} {
    Style
    frame $path -borderwidth 0
    ztk::class $path add token
    foreach p {day dusk night} {
        set c $path.$p
        # A classic frame draws the border of the sheet only with a border of
        # its own.
        frame $c -borderwidth 1 -relief solid
        ztk::class $c add card
        ttk::label $c.name -text [string totitle $p]
        ztk::class $c.name add title
        frame $c.swatch -borderwidth 0 -height 96
        frame $c.swatch.in -borderwidth 0
        frame $c.swatch.in.fill -borderwidth 0
        ztk::accessible $c.swatch -role image
        place $c.swatch.in -x 1 -y 1 -relwidth 1 -width -2 -relheight 1 -height -2
        place $c.swatch.in.fill -x 1 -y 1 -relwidth 1 -width -2 -relheight 1 -height -2
        ttk::button $c.hex -text "" -command [list symbology::token::Copy $path $p]
        ttk::label $c.rgb -text "" -font TkFixedFont
        ttk::label $c.ratio -text "" -justify left
        ztk::class $c.ratio add small
        pack $c.name -side top -anchor w -pady {0 6}
        pack $c.swatch -side top -fill x
        pack $c.hex -side top -anchor w -pady {8 4}
        pack $c.rgb -side top -anchor w
        pack $c.ratio -side top -anchor w -pady {4 0}
        bind $c <Configure> [list $c.ratio configure -wraplength %w]
    }
    ttk::label $path.used -text "Used by"
    ztk::class $path.used add title
    ttk::label $path.usednote -justify left \
        -text "This version of tile57 has no list of the items that use a colour token."
    ztk::class $path.usednote add small
    bind $path <Destroy> [list symbology::token::Destroyed $path %W]
    return $path
}

proc symbology::token::Destroyed {path w} {
    variable shown
    if {$w eq $path} {dict unset shown $path}
}

proc symbology::token::show {path item ground} {
    variable shown
    dict set shown $path [list $item $ground]
    set id [dict get $item id]
    lassign [symbology::colours::edges] outer inner
    foreach p {day dusk night} {
        set c $path.$p
        set hex [dict get $item $p]
        set water [dict get $ground $p]
        $c.swatch configure -background $outer
        $c.swatch.in configure -background [symbology::colours::mix $hex $inner]
        $c.swatch.in.fill configure -background $hex
        ztk::accessible $c.swatch -name "$id, [string totitle $p], $hex"
        $c.hex configure -text $hex
        ztk::accessible $c.hex -name "Copy $hex, $p"
        ztk::tooltip $c.hex "Copy $hex"
        $c.rgb configure -text [symbology::colours::rgb $hex]
        if {$hex eq $water} {
            $c.ratio configure -text "The colour of deep water"
        } else {
            $c.ratio configure -text [format "%.1f:1 on deep water" \
                [symbology::theme contrast $hex $water]]
        }
    }
}

proc symbology::token::palette {path palette} {
    foreach p {day dusk night} {
        ztk::class $path.$p [expr {$p eq $palette ? "add" : "remove"}] current
    }
}

proc symbology::token::Copy {path p} {
    variable shown
    set hex [dict get [lindex [dict get $shown $path] 0] $p]
    clipboard clear
    clipboard append $hex
    symbology::state::set status "Copied $hex."
}

proc symbology::token::SchemeChanged {} {
    variable shown
    dict for {path v} $shown {show $path {*}$v}
}

proc symbology::token::Style {} {
    variable styled
    if {$styled} return
    set styled 1
    ztk::style add {
        Frame.token {
            display: flex; flex-wrap: wrap; align-content: flex-start;
            overflow-y: auto; gap: 12px; padding: 4px 0px 12px 0px;
            background-color: var(--bg);
        }
        Frame.token > Frame.card {
            flex: 1 1 120px; padding: 12px;
            background-color: var(--surface);
            border: 1px solid var(--border);
            border-color: var(--border); border-radius: 6px;
        }
        Frame.token > Frame.current { border-color: var(--accent); }
        Frame.token > TLabel { flex: 1 1 100%; }
        TLabel.title { font-size: 14px; font-weight: 600; color: var(--fg); }
        TLabel.small { font-size: 12px; color: var(--muted); }
        Frame.card > TButton { font-family: monospace; }
    }
    bind all <<SchemeChanged>> {+symbology::token::SchemeChanged}
}
