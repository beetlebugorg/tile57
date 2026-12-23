# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# The pictures of the conformance checks: one for each check that draws a
# chart. They are too large for git, so they are in one archive at a
# release of tile57, and git has the list with the hash of the archive.
#
#   tclsh tools/check-pictures.tcl pack FOLDER -commit REV ?-out DIR?
#   tclsh tools/check-pictures.tcl check ?-base REV?
#   tclsh tools/check-pictures.tcl fetch ?-from ARCHIVE?
#
# Each command reads the folder docs/static/conformance, or the folder of
# -site DIR.
#
# pack makes the archive from FOLDER, which has one file ID.webp for each
# check with a picture. ID is the id of the check in results.json. REV is
# the commit of tile57 that drew the pictures. It must be the commit of the
# last run in results.json, so a picture never shows another engine than
# the result beside it. Equal pictures become one file. pack writes
# checks-HASH.tar to DIR (default: the working folder), the list
# pictures.txt, and the key `picture` of each check in results.json. Then
# it prints the command that puts the archive at the release.
#
# check compares results.json with the list, and fails when one of them has
# a picture that the other does not have. With -base, it also gets the
# archive and checks it when the list differs from the list of REV. So a
# land fails when the archive is not at the release yet.
#
# fetch gets the archive, checks its hash, and writes the pictures to the
# folder check/ of the site. The docs workflow runs it. That folder is not
# in git.
#
# pictures.txt:
#   tile57 COMMIT
#   archive NAME SHA256 BYTES
#   size WIDTH HEIGHT
#   NAME ID ...            one line for each picture. NAME is the start of
#                          the SHA-256 of the file: 16 digits
# The page finds a picture at check/NAME.webp.
#
# The repository is public, and the charts of some checks are not. So the
# archive has pictures only: pack and fetch stop at a file that is not a
# WebP picture of the one size, or that has a part with text (EXIF, XMP, a
# color profile, bytes after the end). The names are hashes, and the tar
# headers have no user and no time. The same pictures give the same bytes.

namespace eval pictures {
    variable root [file dirname [file dirname [file normalize [info script]]]]
    variable url https://github.com/beetlebugorg/tile57/releases/download/conformance-data
    variable site [file join $root docs static conformance]
    variable largest 1000
}

proc pictures::slurp {file {binary 1}} {
    set f [open $file]
    if {$binary} {fconfigure $f -translation binary} else {fconfigure $f -encoding utf-8}
    try {return [read $f]} finally {close $f}
}
proc pictures::spit {file data {binary 1}} {
    set f [open $file w]
    if {$binary} {fconfigure $f -translation binary} else {fconfigure $f -encoding utf-8 -translation lf}
    try {puts -nonewline $f $data} finally {close $f}
}

# The SHA-256 of each file, in the order of the list.
proc pictures::sha {files} {
    set tool [expr {[auto_execok sha256sum] ne "" ? "sha256sum" : "shasum -a 256"}]
    set out {}
    for {set i 0} {$i < [llength $files]} {incr i 400} {
        foreach line [split [exec {*}$tool {*}[lrange $files $i $i+399]] \n] {
            # A \ comes before the hash when the name of the file has one.
            lappend out [string range [string trimleft $line \\] 0 63]
        }
    }
    if {[llength $out] != [llength $files]} {error "the hash tool gave [llength $out] hashes for [llength $files] files"}
    return $out
}

# The width and the height of a WebP picture. A file with anything else
# than pixels is an error: a name of a chart could be in it.
proc pictures::webp {data name} {
    if {[binary scan $data a4iua4 riff size kind] != 3 || $riff ne "RIFF" || $kind ne "WEBP"} {error "$name is not a WebP picture"}
    if {$size + 8 != [string length $data]} {error "$name has bytes after its end, or it is cut"}
    set at 12
    set dims {}
    while {$at < [string length $data]} {
        if {[binary scan $data @${at}a4iu id n] != 2 || $at + 8 + $n > [string length $data]} {error "$name has a part that is cut"}
        set p [expr {$at + 8}]
        switch -- $id {
            "VP8 " {
                if {[binary scan $data @${p}x3H6susu start w h] != 3 || $start ne "9d012a"} {error "$name has no key frame"}
                set dims [list [expr {$w & 0x3fff}] [expr {$h & 0x3fff}]]
            }
            VP8L {
                if {[binary scan $data @${p}H2iu start bits] != 2 || $start ne "2f"} {error "$name has no picture data"}
                set dims [list [expr {($bits & 0x3fff) + 1}] [expr {(($bits >> 14) & 0x3fff) + 1}]]
            }
            VP8X {
                binary scan $data @${p}cu flags
                if {$flags & 0x2e} {error "$name has a color profile, EXIF, XMP, or an animation"}
            }
            ALPH {}
            default {error "$name has the part \"[string trim $id]\""}
        }
        set at [expr {$p + $n + ($n & 1)}]
    }
    if {$dims eq ""} {error "$name has no picture"}
    return $dims
}

# ---- tar: only plain files with the names of the list --------------------

proc pictures::header {name size} {
    set h [binary format a100a8a8a8a12a12a8a1a100a6a2x247 $name 0000644 0000000 0000000 \
        [format %011o $size] 00000000000 "        " 0 "" "ustar" 00]
    binary scan $h cu* bytes
    set sum 0
    foreach b $bytes {incr sum $b}
    return [string replace $h 148 155 [binary format a8 [format "%06o\0 " $sum]]]
}

# The files of an archive, as NAME DATA ...
proc pictures::untar {data} {
    set out {}
    set at 0
    set end [string length $data]
    while {$at + 512 <= $end} {
        binary scan $data @${at}a100x24a12x20a1 name size type
        set name [string trimright $name \0]
        if {$name eq ""} {
            if {[string trim [string range $data $at end] \0] ne ""} {error "the archive has bytes after its end"}
            return $out
        }
        if {$type ne "0" || ![regexp {^[0-9a-f]{16}\.webp$} $name]} {error "the archive has the entry \"$name\""}
        if {[scan [string trim $size " \0"] %o n] != 1 || $at + 512 + $n > $end} {error "the archive is cut in $name"}
        set head [string range $data $at [expr {$at + 511}]]
        if {$head ne [header $name $n]} {error "the header of $name is not one of pack"}
        lappend out $name [string range $data [expr {$at + 512}] [expr {$at + 511 + $n}]]
        set at [expr {$at + 512 + ($n + 511) / 512 * 512}]
    }
    error "the archive is cut"
}

# ---- The list and results.json -------------------------------------------

# The dict of a list: tile57, archive {name sha bytes}, size {w h}, and
# files {NAME {ID ...}}.
proc pictures::parse {text} {
    set d [dict create tile57 "" archive "" size "" files {}]
    foreach line [split [string trim $text] \n] {
        if {[regexp {^tile57 ([0-9a-f]{40})$} $line -> v]} {dict set d tile57 $v; continue}
        if {[regexp {^archive (checks-[0-9a-f]{16}\.tar) ([0-9a-f]{64}) (\d+)$} $line -> n s b]} {dict set d archive [list $n $s $b]; continue}
        if {[regexp {^size (\d+) (\d+)$} $line -> w h]} {dict set d size [list $w $h]; continue}
        if {![regexp {^([0-9a-f]{16})((?: [0-9a-f]{8})+)$} $line -> name ids]} {error "pictures.txt: the line \"$line\""}
        if {[dict exists $d files $name]} {error "pictures.txt has $name two times"}
        dict set d files $name [string trim $ids]
    }
    foreach k {tile57 archive size} {if {[dict get $d $k] eq ""} {error "pictures.txt has no line \"$k\""}}
    return $d
}
proc pictures::readList {} {
    variable site
    return [parse [slurp [file join $site pictures.txt]]]
}
proc pictures::Site {opts} {
    variable site
    if {[dict exists $opts -site]} {set site [file normalize [dict get $opts -site]]}
    return $site
}

# The commit of the last run, and the picture of each check ("" for none).
# spec-page.tcl writes each check on a line of its own, and the runs on one
# line or more, the last run at the end.
proc pictures::results {text} {
    set commit ""
    set checks {}
    foreach line [split $text \n] {
        foreach {- v} [regexp -all -inline {"tile57": \{"version": "[^"]*", "commit": "([0-9a-f]{40})"\}} $line] {set commit $v}
        if {[regexp {^\{"id": "([0-9a-f]{8})", "rule": } $line -> id]} {
            set p ""
            regexp {, "picture": "([^"]*)"} $line -> p
            dict set checks $id $p
        }
    }
    if {$commit eq "" || $checks eq ""} {error "results.json has no run or no check in the form of spec-page.tcl"}
    return [list $commit $checks]
}

# The text of results.json with the pictures of the list, or with none when
# the list is of another commit than the last run.
proc pictures::mark {text list} {
    lassign [results $text] commit
    set of {}
    if {$list ne "" && [dict get $list tile57] eq $commit} {
        dict for {name ids} [dict get $list files] {foreach id $ids {dict set of $id $name}}
    }
    set out {}
    foreach line [split $text \n] {
        if {[regexp {^\{"id": "([0-9a-f]{8})", "rule": } $line -> id]} {
            regsub {, "picture": "[^"]*"} $line {} line
            if {[dict exists $of $id]} {
                regsub {\}(,?)$} $line ", \"picture\": \"[dict get $of $id]\"\}\\1" line
            }
        }
        lappend out $line
    }
    return [join $out \n]
}

# ---- The commands --------------------------------------------------------

proc pictures::pack {folder args} {
    variable largest
    variable url
    set dir [Site $args]
    set out [expr {[dict exists $args -out] ? [dict get $args -out] : [pwd]}]
    if {![dict exists $args -commit]} {error "pack needs -commit REV: the commit of tile57 that drew the pictures"}
    set text [slurp [file join $dir results.json] 0]
    lassign [results $text] commit checks
    if {[dict get $args -commit] ne $commit} {error "the last run of results.json is of $commit, and the pictures are of [dict get $args -commit]"}
    set files [lsort [glob -nocomplain -directory $folder *]]
    if {![llength $files]} {error "$folder has no file"}
    set size ""
    foreach f $files {
        set name [file tail $f]
        if {![regexp {^([0-9a-f]{8})\.webp$} $name -> id]} {error "$name is not ID.webp"}
        if {![dict exists $checks $id]} {error "results.json has no check $id"}
        set dims [webp [slurp $f] $name]
        if {$size eq ""} {set size $dims}
        if {$dims ne $size} {error "$name has the size [join $dims x], and the first picture has [join $size x]"}
    }
    if {[tcl::mathfunc::max {*}$size] > $largest} {error "the pictures are [join $size x]: at most $largest pixels wide and high"}
    set names {}
    set source {}
    foreach f $files sha [sha $files] {
        set name [string range $sha 0 15]
        # 16 digits are enough for the names, and this finds the case where
        # they are not.
        if {[dict exists $source $name] && [lindex [dict get $source $name] 1] ne $sha} {error "two pictures have the name $name"}
        dict lappend names $name [file rootname [file tail $f]]
        dict set source $name [list $f $sha]
    }
    set tar {}
    foreach name [lsort [dict keys $names]] {
        set data [slurp [lindex [dict get $source $name] 0]]
        set n [string length $data]
        lappend tar [header $name.webp $n] $data [string repeat \0 [expr {-$n % 512}]]
    }
    lappend tar [string repeat \0 1024]
    file mkdir $out
    set temp [file join $out checks.part]
    spit $temp [join $tar ""]
    set sha [lindex [sha [list $temp]] 0]
    set archive [file join $out checks-[string range $sha 0 15].tar]
    file rename -force $temp $archive
    set list "tile57 $commit\narchive [file tail $archive] $sha [file size $archive]\nsize $size\n"
    foreach name [lsort [dict keys $names]] {append list "$name [lsort [dict get $names $name]]\n"}
    spit [file join $dir pictures.txt] $list 0
    spit [file join $dir results.json] [mark $text [parse $list]] 0
    return "check-pictures: [llength $files] checks, [dict size $names] pictures, [file size $archive] bytes\n[file normalize $archive]\nPut it at the release: gh release upload [file tail $url] [file tail $archive]"
}

# The data of the archive, with its hash and each picture checked, as
# NAME DATA ...
proc pictures::archive {list {from ""}} {
    variable url
    lassign [dict get $list archive] name sha bytes
    if {$from eq ""} {
        close [file tempfile from]
        set temp $from
        if {[catch {exec curl -fsSL --retry 4 --retry-delay 3 --max-filesize $bytes -o $temp $url/$name 2>@1} why]} {
            file delete $temp
            error "the archive $name did not come from the release [file tail $url]: [lindex [split $why \n] 0]"
        }
    }
    try {
        if {[file size $from] != $bytes || [lindex [sha [list $from]] 0] ne $sha} {error "the archive $name has another hash than pictures.txt"}
        set files [untar [slurp $from]]
    } finally {
        if {[info exists temp]} {file delete $temp}
    }
    set want [lmap n [dict keys [dict get $list files]] {string cat $n .webp}]
    if {[lsort [dict keys $files]] ne [lsort $want]} {error "the archive $name has other files than pictures.txt"}
    dict for {n data} $files {
        if {[webp $data $n] ne [dict get $list size]} {error "$n has another size than pictures.txt"}
    }
    return $files
}

proc pictures::check {args} {
    variable root
    set dir [Site $args]
    lassign [results [slurp [file join $dir results.json] 0]] commit checks
    set with [dict filter $checks script {id p} {expr {$p ne ""}}]
    if {![file exists [file join $dir pictures.txt]]} {
        if {[dict size $with]} {error "[dict size $with] checks have a picture, and there is no pictures.txt"}
        return "check-pictures: no pictures"
    }
    set list [readList]
    if {[dict get $list tile57] ne $commit} {error "the pictures are of [dict get $list tile57], and the last run is of $commit: make them again, or take pictures.txt away and run spec-page.tcl make"}
    set of {}
    dict for {name ids} [dict get $list files] {
        foreach id $ids {
            if {[dict exists $of $id]} {error "pictures.txt has two pictures for the check $id"}
            dict set of $id $name
        }
    }
    dict for {id name} $with {
        if {![dict exists $of $id]} {error "the check $id has a picture, and pictures.txt has none for it"}
        if {[dict get $of $id] ne $name} {error "the check $id has the picture $name, and pictures.txt has [dict get $of $id]"}
    }
    dict for {id name} $of {
        if {![dict exists $with $id]} {error "pictures.txt has a picture for $id, and results.json has none for it"}
    }
    set out "check-pictures: [dict size $with] of [dict size $checks] checks have a picture"
    if {[dict exists $args -base]} {
        set old ""
        catch {set old [exec git -C $root show [dict get $args -base]:docs/static/conformance/pictures.txt]}
        if {[string trim $old] ne [string trim [slurp [file join $dir pictures.txt] 0]]} {
            archive $list
            append out ", and the archive is at the release"
        }
    }
    return $out
}

proc pictures::fetch {args} {
    set dir [Site $args]
    if {![file exists [file join $dir pictures.txt]]} {return "check-pictures: no pictures"}
    set files [archive [readList] [expr {[dict exists $args -from] ? [dict get $args -from] : ""}]]
    set to [file join $dir check]
    file mkdir $to
    foreach f [glob -nocomplain -directory $to *.webp] {
        if {![dict exists $files [file tail $f]]} {file delete $f}
    }
    dict for {name data} $files {spit [file join $to $name] $data}
    return "check-pictures: [dict size $files] pictures in $to"
}

if {[info exists argv0] && [file normalize $argv0] eq [file normalize [info script]]} {
    set verb [lindex $argv 0]
    set rest [lrange $argv 1 end]
    set known [dict create pack {-commit -out -site} check {-base -site} fetch {-from -site}]
    set opts [expr {$verb eq "pack" ? [lrange $rest 1 end] : $rest}]
    set good [expr {[dict exists $known $verb] && [llength $opts] % 2 == 0 && ($verb ne "pack" || [llength $rest])}]
    if {$good} {foreach {k v} $opts {if {$k ni [dict get $known $verb]} {set good 0}}}
    if {!$good} {
        puts stderr "usage: check-pictures.tcl pack FOLDER -commit REV ?-out DIR? ?-site DIR?\n       check-pictures.tcl check ?-base REV? ?-site DIR?\n       check-pictures.tcl fetch ?-from ARCHIVE? ?-site DIR?"
        exit 2
    }
    if {[catch {pictures::$verb {*}$rest} out]} {
        puts stderr "check-pictures: $out"
        exit 1
    }
    puts $out
}
