# The splitter of the symbology app: a focusable frame between two panes
# of a flex container. It is not a panedwindow sash: a sash has no keys
# and no separator role.
#
#   symbology::splitter::create PATH -container C -after A ?OPTION VALUE ...?
#   symbology::splitter::ratio PATH ?R?   ;# the share of the after pane, 0.0 to 1.0
#   symbology::splitter::shown PATH       ;# the share on the screen now
#   symbology::splitter::reset PATH       ;# back to the default share
#   symbology::splitter::default PATH R   ;# another default share
#   symbology::splitter::limits PATH      ;# {MIN MAX}: the shares that the limits allow
#   symbology::splitter::wide PATH ?BOOL? ;# 1: the after pane fills the container
#
# The options:
#
#   -container C    the flex container of the two panes and the splitter
#   -before B       the pane before the splitter (left, or above)
#   -after A        the pane after the splitter (right, or below)
#   -orient O       horizontal (the panes side by side) or vertical
#   -min-before N   the smallest size of the pane before, in px
#   -min-after N    the smallest size of the pane after, in px
#   -ratio R        the share of the after pane of the container size
#   -default R      the share of a reset
#   -step R         the change of one arrow key
#   -name TEXT      the name of the separator for a screen reader
#   -label TEXT     the after pane in the description, such as "the detail"
#   -command CMD    runs as CMD RATIO after a change by the user
#   -apply CMD      runs as CMD PX in place of the flex basis, for a
#                   container that is not a flex container
#
# The splitter sets the flex basis of the after pane. The pane before it
# fills the rest of the space, so it needs "flex: 1 1 0" in its style.
# In the wide form, the pane before and the splitter get the style class
# "gone" (the sheet gives it "display: none"), and the after pane grows.
# The share stays as it is for the end of the wide form.
#
# The mouse: a drag moves the splitter, and a double click resets it. The
# keys, with the focus on the splitter: Left and Right (Up and Down for a
# vertical splitter) move it by one step. Home and End go to the limits.
# Return and Primary+0 reset it.

namespace eval symbology::splitter {
    # PATH -> the dict of the options and the drag state.
    variable data {}
}

proc symbology::splitter::create {path args} {
    variable data
    set d [dict create container {} before {} after {} orient horizontal \
        min-before 0 min-after 0 ratio 0.5 default 0.5 step 0.05 \
        name "Resize the panes" label "the second pane" command {} apply {} grab {}]
    foreach {opt v} $args {
        set k [string range $opt 1 end]
        if {![dict exists $d $k] || $k in {grab wide}} {
            error "bad option \"$opt\": must be -container, -before, -after, -orient, -min-before, -min-after, -ratio, -default, -step, -name, -label, -command, or -apply"
        }
        dict set d $k $v
    }
    foreach k {container after} {
        if {[dict get $d $k] eq ""} {error "symbology::splitter::create needs -$k"}
    }
    if {[dict get $d orient] ni {horizontal vertical}} {
        error "bad orient \"[dict get $d orient]\": must be horizontal or vertical"
    }
    foreach k {ratio default step} {
        set v [dict get $d $k]
        if {![string is double -strict $v] || $v < 0 || $v > 1} {
            error "bad -$k \"$v\": must be a number from 0 to 1"
        }
    }
    set horizontal [expr {[dict get $d orient] eq "horizontal"}]
    frame $path -takefocus 1 -borderwidth 0 -highlightthickness 2 \
        -width 9 -height 9 -cursor [expr {$horizontal ? "sb_h_double_arrow" : "sb_v_double_arrow"}]
    ztk::class $path add splitter
    if {!$horizontal} {ztk::class $path add vertical}
    frame $path.line -borderwidth 0 -highlightthickness 0 -width 1 -height 1
    ztk::class $path.line add line
    if {$horizontal} {
        place $path.line -relx 0.5 -rely 0 -relheight 1 -anchor n
    } else {
        place $path.line -relx 0 -rely 0.5 -relwidth 1 -anchor w
    }
    dict set d wide 0
    dict set data $path $d

    set before [expr {$horizontal ? "Left" : "Up"}]
    set next [expr {$horizontal ? "Right" : "Down"}]
    bind $path <Key-$before> "[list symbology::splitter::Step $path 1]; break"
    bind $path <Key-$next> "[list symbology::splitter::Step $path -1]; break"
    bind $path <Key-Home> "[list symbology::splitter::Edge $path max]; break"
    bind $path <Key-End> "[list symbology::splitter::Edge $path min]; break"
    bind $path <Key-Return> "[list symbology::splitter::User $path reset]; break"
    bind $path <Key-KP_Enter> "[list symbology::splitter::User $path reset]; break"
    set primary [expr {[tk windowingsystem] eq "aqua" ? "Command" : "Control"}]
    bind $path <$primary-Key-0> "[list symbology::splitter::User $path reset]; break"
    bind $path <ButtonPress-1> [list symbology::splitter::Press $path %X %Y]
    bind $path <B1-Motion> [list symbology::splitter::Drag $path %X %Y]
    bind $path <ButtonRelease-1> [list symbology::splitter::Release $path]
    bind $path <Double-Button-1> [list symbology::splitter::User $path reset]
    bind $path <Destroy> [list symbology::splitter::Forget $path]
    bind [dict get $d container] <Configure> +[list symbology::splitter::Layout $path]
    Describe $path
    return $path
}

proc symbology::splitter::Forget {path} {
    variable data
    dict unset data $path
}

# The size of the container and of the splitter on the main axis.
proc symbology::splitter::Sizes {path} {
    variable data
    set d [dict get $data $path]
    set c [dict get $d container]
    if {[dict get $d orient] eq "horizontal"} {
        return [list [winfo width $c] [winfo width $path]]
    }
    return [list [winfo height $c] [winfo height $path]]
}

proc symbology::splitter::Round {r} {
    return [expr {round($r * 10000) / 10000.0}]
}

proc symbology::splitter::limits {path} {
    variable data
    set d [dict get $data $path]
    lassign [Sizes $path] size bar
    if {$size <= 0} {return {0.0 1.0}}
    set lo [expr {double([dict get $d min-after]) / $size}]
    set hi [expr {double($size - $bar - [dict get $d min-before]) / $size}]
    if {$hi < $lo} {set hi $lo}
    return [list [Round $lo] [Round $hi]]
}

proc symbology::splitter::Clamp {path r} {
    lassign [limits $path] lo hi
    if {$r < $lo} {set r $lo}
    if {$r > $hi} {set r $hi}
    return [Round $r]
}

proc symbology::splitter::ratio {path args} {
    variable data
    if {[llength $args] > 1} {
        error "wrong # args: should be \"symbology::splitter::ratio path ?ratio?\""
    }
    if {[llength $args]} {
        set r [lindex $args 0]
        if {![string is double -strict $r] || $r < 0 || $r > 1} {
            error "bad ratio \"$r\": must be a number from 0 to 1"
        }
        dict set data $path ratio [Round $r]
        Layout $path
    }
    return [dict get $data $path ratio]
}

# The share of the after pane on the screen: the stored share within the
# limits of the size now.
proc symbology::splitter::shown {path} {
    variable data
    return [Clamp $path [dict get $data $path ratio]]
}

proc symbology::splitter::default {path r} {
    variable data
    dict set data $path default [Round $r]
}

proc symbology::splitter::reset {path} {
    variable data
    ratio $path [dict get $data $path default]
}

# Sets the basis of the after pane from the share.
proc symbology::splitter::Layout {path} {
    variable data
    if {![dict exists $data $path]} return
    set d [dict get $data $path]
    if {[dict get $d wide]} return
    lassign [Sizes $path] size bar
    if {$size <= 1} return
    set px [expr {round([shown $path] * $size)}]
    if {[dict get $d apply] ne ""} {
        uplevel #0 [linsert [dict get $d apply] end $px]
    } else {
        flex [dict get $d after] -basis $px -grow 0 -shrink 0
    }
    Describe $path
}

proc symbology::splitter::Describe {path} {
    variable data
    set d [dict get $data $path]
    set pct [expr {round([shown $path] * 100)}]
    set axis [expr {[dict get $d orient] eq "horizontal" ? "width" : "height"}]
    set label [dict get $d label]
    set label "[string toupper [string index $label 0]][string range $label 1 end]"
    ztk::accessible $path -role separator -name [dict get $d name] \
        -description "$label has $pct % of the $axis."
}

# A change by the user: the new share, the layout, and the command.
proc symbology::splitter::User {path how {r {}}} {
    variable data
    switch -- $how {
        reset {set r [dict get $data $path default]}
        set {set r [Clamp $path $r]}
    }
    ratio $path $r
    set cmd [dict get $data $path command]
    if {$cmd ne ""} {uplevel #0 [linsert $cmd end [dict get $data $path ratio]]}
    return [dict get $data $path ratio]
}

# One arrow key: DIR 1 grows the after pane, -1 shrinks it.
proc symbology::splitter::Step {path dir} {
    variable data
    set r [expr {[shown $path] + $dir * [dict get $data $path step]}]
    User $path set $r
}

# Home (max: the pane before at its limit) and End (min: the pane after
# at its limit).
proc symbology::splitter::Edge {path which} {
    lassign [limits $path] lo hi
    User $path set [expr {$which eq "max" ? $hi : $lo}]
}

proc symbology::splitter::Press {path x y} {
    variable data
    focus $path
    set horizontal [expr {[dict get $data $path orient] eq "horizontal"}]
    # The place of the pointer in the splitter, kept for the drag.
    set off [expr {$horizontal ? $x - [winfo rootx $path] : $y - [winfo rooty $path]}]
    dict set data $path grab $off
}

proc symbology::splitter::Drag {path x y} {
    variable data
    set d [dict get $data $path]
    if {[dict get $d grab] eq ""} return
    set c [dict get $d container]
    lassign [Sizes $path] size bar
    if {$size <= 0} return
    if {[dict get $d orient] eq "horizontal"} {
        set start [expr {$x - [dict get $d grab] - [winfo rootx $c]}]
    } else {
        set start [expr {$y - [dict get $d grab] - [winfo rooty $c]}]
    }
    set r [Clamp $path [expr {double($size - $start - $bar) / $size}]]
    ratio $path $r
}

proc symbology::splitter::Release {path} {
    variable data
    if {[dict get $data $path grab] eq ""} return
    dict set data $path grab {}
    set cmd [dict get $data $path command]
    if {$cmd ne ""} {uplevel #0 [linsert $cmd end [dict get $data $path ratio]]}
}

proc symbology::splitter::wide {path args} {
    variable data
    if {[llength $args] > 1} {
        error "wrong # args: should be \"symbology::splitter::wide path ?bool?\""
    }
    if {[llength $args] == 0} {return [dict get $data $path wide]}
    set on [expr {[lindex $args 0] ? 1 : 0}]
    set d [dict get $data $path]
    if {$on == [dict get $d wide]} {return $on}
    if {[dict get $d before] eq ""} {error "symbology::splitter::wide needs -before"}
    dict set data $path wide $on
    foreach w [list [dict get $d before] $path] {
        ztk::class $w [expr {$on ? "add" : "remove"}] gone
    }
    if {$on} {
        flex [dict get $d after] -basis 0 -grow 1 -shrink 1
    } else {
        Layout $path
    }
    return $on
}
