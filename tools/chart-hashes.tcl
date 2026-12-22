# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Renders a fixed set of NOAA charts with `tile57 png` and writes the
# SHA-256 of the pixels of each picture, so that two platforms compare
# with diff (#102).
#
#   tclsh tools/chart-hashes.tcl ?-tile57 PATH? ?-dir DIR? ?-o FILE?
#
# -tile57 is the program (default zig-out/bin/tile57, with .exe on
# Windows), -dir the folder of the charts and the pictures (default
# zig-out/chart-hashes), -o the list (default standard output).
#
# Each chart is downloaded once from https://charts.noaa.gov/ENCs/ with
# curl and unpacked with unzip, or with tar where unzip is missing. Each
# view is rendered at 1024x768 with the palettes day and night. The
# hash is of the decoded pixels, RGBA with rows from the top, so that
# the compression of the PNG does not count. The list gives the commit,
# the SHA-256 of each zip (NOAA publishes new editions, and a different
# zip is a different chart), each command, and each hash.

set charts {
    US5MD1MC {-76.4625 38.9625} {12 14 16}
    US4MD81M {-76.13 38.61} {10 11 13}
    US5WA28M {-122.73162 48.07968} {12 14 16}
    US5NY1CM {-74.0469 40.65167} {12 14 16}
    US5TX22M {-97.10 27.69} {10 11 13}
}
set size 1024x768

proc fail {msg} {
    puts stderr "chart-hashes: $msg"
    exit 1
}

# The SHA-256 of a file, with the tool of the system.
proc sha256 {path} {
    foreach cmd {{sha256sum} {shasum -a 256}} {
        if {[auto_execok [lindex $cmd 0]] eq ""} continue
        return [lindex [exec {*}$cmd $path] 0]
    }
    fail "no sha256sum or shasum"
}

# The pixels of a PNG of 8 bits for each sample with no interlace, with
# the filters of each row undone.
proc pngPixels {path} {
    set f [open $path rb]
    set d [read $f]
    close $f
    if {[string range $d 0 7] ne "\x89PNG\r\n\x1a\n"} { fail "$path: not a PNG" }
    set i 8
    set idat ""
    while {$i < [string length $d]} {
        binary scan $d @${i}Iu n
        set type [string range $d [expr {$i + 4}] [expr {$i + 7}]]
        set body [string range $d [expr {$i + 8}] [expr {$i + 7 + $n}]]
        incr i [expr {12 + $n}]
        switch -- $type {
            IHDR {
                binary scan $body IuIucucucucucu w h depth color - - lace
                if {$depth != 8 || $lace != 0} { fail "$path: depth $depth, interlace $lace" }
                set bpp [dict get {6 4 2 3 0 1 4 2} $color]
            }
            IDAT { append idat $body }
            IEND break
        }
    }
    set z [zlib decompress $idat]
    set stride [expr {$w * $bpp}]
    set prev [lrepeat $stride 0]
    set out {}
    set p 0
    for {set y 0} {$y < $h} {incr y} {
        binary scan $z @${p}cu filter
        binary scan $z @[expr {$p + 1}]cu$stride line
        incr p [expr {$stride + 1}]
        set row {}
        for {set x 0} {$x < $stride} {incr x} {
            set v [lindex $line $x]
            set a [expr {$x >= $bpp ? [lindex $row [expr {$x - $bpp}]] : 0}]
            set b [lindex $prev $x]
            switch $filter {
                0 {}
                1 { set v [expr {($v + $a) & 255}] }
                2 { set v [expr {($v + $b) & 255}] }
                3 { set v [expr {($v + (($a + $b) >> 1)) & 255}] }
                4 {
                    set c [expr {$x >= $bpp ? [lindex $prev [expr {$x - $bpp}]] : 0}]
                    set pa [expr {abs($b - $c)}]
                    set pb [expr {abs($a - $c)}]
                    set pc [expr {abs($a + $b - 2 * $c)}]
                    set pr [expr {$pa <= $pb && $pa <= $pc ? $a : ($pb <= $pc ? $b : $c)}]
                    set v [expr {($v + $pr) & 255}]
                }
                default { fail "$path: filter $filter" }
            }
            lappend row $v
        }
        append out [binary format cu* $row]
        set prev $row
    }
    return $out
}

set root [file dirname [file dirname [file normalize [info script]]]]
set exe [expr {$tcl_platform(platform) eq "windows" ? "tile57.exe" : "tile57"}]
set opts [dict create -tile57 [file join $root zig-out bin $exe] -dir [file join $root zig-out chart-hashes] -o ""]
if {[llength $argv] % 2} { fail "usage: tclsh tools/chart-hashes.tcl ?-tile57 PATH? ?-dir DIR? ?-o FILE?" }
foreach {k v} $argv {
    if {![dict exists $opts $k]} { fail "unknown option $k" }
    dict set opts $k $v
}
set tile57 [dict get $opts -tile57]
set dir [dict get $opts -dir]
if {![file executable $tile57]} { fail "no program $tile57: run zig build" }
file mkdir $dir [file join $dir png]

set commit [string trim [exec git -C $root rev-parse --short=8 HEAD]]
set lines [list "tile57 $commit, $tcl_platform(os) $tcl_platform(machine)" "" "zips:"]
foreach {name center zooms} $charts {
    set zip [file join $dir $name.zip]
    if {![file exists $zip]} {
        exec curl -s -f -o $zip https://charts.noaa.gov/ENCs/$name.zip
    }
    set cell [file join $dir $name ENC_ROOT $name $name.000]
    if {![file exists $cell]} {
        set to [file join $dir $name]
        file mkdir $to
        if {[auto_execok unzip] ne ""} {
            exec unzip -q -o $zip -d $to
        } else {
            exec tar -xf $zip -C $to
        }
    }
    lappend lines "[sha256 $zip]  $name.zip"
}
lappend lines "" "pictures: tile57 png NAME.000 --view LON,LAT,ZOOM --size $size --palette PALETTE, SHA-256 of the RGBA rows"
foreach {name center zooms} $charts {
    set cell [file join $dir $name ENC_ROOT $name $name.000]
    lassign $center lon lat
    foreach z $zooms {
        foreach palette {day night} {
            set png [file join $dir png $name-z$z-$palette.png]
            exec $tile57 png $cell --view $lon,$lat,$z --size $size --palette $palette -o $png 2>@1
            set raw [file join $dir png raw.bin]
            set f [open $raw wb]
            puts -nonewline $f [pngPixels $png]
            close $f
            lappend lines "[sha256 $raw]  $name --view $lon,$lat,$z --palette $palette"
            file delete $raw
        }
    }
}
set text [join $lines \n]\n
if {[dict get $opts -o] eq ""} {
    puts -nonewline $text
} else {
    set f [open [dict get $opts -o] w]
    puts -nonewline $f $text
    close $f
}
