# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Shows a file of `tile57 drawing`, a view or a region, in a window of ztk: a
# drag moves the chart, the wheel or a pinch zooms, and n goes through day, dusk, and night.
#
#   ztk tools/drawing/view.tcl annapolis.t57 ?800x480?
#
# With no FILE it shows chart.t57 of its own folder. So a zip of the three
# scripts and a chart, with this one as main.tcl, is an app for a small board.

foreach f {drawing region} {source [file join [file dirname [info script]] $f.tcl]}
if {![info exists argv]} {set argv {}} ;# a board with no operating system has none
lassign $argv file size
if {$file eq ""} {set file [file join [file dirname [info script]] chart.t57]}
wm title . "tile57 drawing"
wm geometry . [expr {$size eq "" ? "800x480" : $size}]
canvas .c -highlightthickness 0 -borderwidth 0 -confine 0
pack .c -fill both -expand 1
update idletasks
set d [drawing::read $file]
if {[dict exists $d block]} {
    region::open .c $d
    bind .c <ButtonPress-1> {set last {%x %y}}
    bind .c <B1-Motion> {
        region::pan .c [expr {%x - [lindex $last 0]}] [expr {%y - [lindex $last 1]}]
        set last {%x %y}
    }
    proc zoom {f x y} {region::zoom .c $f $x $y}
    proc palette {name} {region::palette .c $name}
} else {
    drawing::show .c $d
    .c view center 0 0
    bind .c <ButtonPress-1> {.c scan mark %x %y}
    bind .c <B1-Motion> {.c scan dragto %x %y 1}
    proc zoom {f x y} {drawing::zoom .c $f [.c canvasx $x] [.c canvasy $y]}
    proc palette {name} {drawing::palette .c $name}
}
label .note -text "Not for navigation"
place .note -relx 1 -rely 1 -anchor se
bind .c <MouseWheel> {zoom [expr {2.0 ** (%D / 480.0)}] %x %y}
bind .c <<PinchBegan>> {set pinch 1.0}
bind .c <<PinchMoved>> {zoom [expr {%d / $pinch}] %x %y; set pinch %d}
set palettes {day dusk night}
bind . <Key-n> {set palettes [list {*}[lrange $palettes 1 end] [lindex $palettes 0]]; palette [lindex $palettes 0]}
