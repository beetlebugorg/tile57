# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# The pictures of the conformance checks: one for each check that draws a
# chart. They are too large for git, so they are in one archive at a
# release of tile57, and git has the list with the hash of the archive.
#
#   tclsh tools/check-pictures.tcl pack FOLDER -commit REV ?-out DIR? ?-lost ok?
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
# checks-HASH.tar to DIR (default: the working folder) and the list
# pictures.txt. Then it prints the command that puts the archive at the
# release. A check that had a picture in the old list and has none now stops
# pack. With -lost ok, the list names these checks.
#
# check compares the list with results.json: the same commit, and only
# checks that are there. With -base, it also compares it with the list of
# the commit REV. When the list is another one, a check that lost its
# picture must have its name in the list, and check gets the archive. So a
# land fails when the archive is not at the release yet. A run with no
# pictures has no list: remove pictures.txt in the commit of its results. With
# the results of the same run as the list of REV, a missing list is an error.
#
# fetch gets the archive, checks its hash, and writes shots/ID.webp of the
# site for each check. The docs workflow runs it before it makes the pages
# of the checks. These files are not in git.
#
# pictures.txt:
#   tile57 COMMIT
#   archive NAME SHA256 BYTES
#   size WIDTH HEIGHT
#   lost ID ...            the checks that had a picture before. This line
#                          can be missing
#   NAME ID ...            one line for each picture. NAME is the start of
#                          the SHA-256 of the file: 16 digits
#
# The repository is public, and the charts of some checks are not. So the
# archive has pictures only: pack and fetch stop at a file that is not a
# WebP picture of the one size, or that has a part with text (EXIF, XMP, a
# color profile, bytes after the end). The names are hashes, and the tar
# headers have no user and no time. The same pictures give the same bytes.
# No tool sees a text that is drawn in a picture. So draw the pictures with
# no names of objects.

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

# The dict of a list: tile57, archive {name sha bytes}, size {w h}, lost
# {ID ...}, and files {NAME {ID ...}}.
proc pictures::parse {text} {
    set d [dict create tile57 "" archive "" size "" lost {} files {}]
    foreach line [split [string trim $text] \n] {
        if {[regexp {^tile57 ([0-9a-f]{40})$} $line -> v]} {dict set d tile57 $v; continue}
        if {[regexp {^archive (checks-[0-9a-f]{16}\.tar) ([0-9a-f]{64}) (\d+)$} $line -> n s b]} {dict set d archive [list $n $s $b]; continue}
        if {[regexp {^size (\d+) (\d+)$} $line -> w h]} {dict set d size [list $w $h]; continue}
        if {[regexp {^lost((?: [0-9a-f]{8})+)$} $line -> ids]} {dict set d lost [string trim $ids]; continue}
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

# The commit of the last run, and the ids of the checks. spec-page.tcl
# writes each check on a line of its own, and the runs on one line or more,
# the last run at the end.
proc pictures::results {dir} {
    set commit ""
    set ids {}
    foreach line [split [slurp [file join $dir results.json] 0] \n] {
        foreach {- v} [regexp -all -inline {"tile57": \{"version": "[^"]*", "commit": "([0-9a-f]{40})"\}} $line] {set commit $v}
        if {[regexp {^\{"id": "([0-9a-f]{8})", "rule": } $line -> id]} {dict set ids $id 1}
    }
    if {$commit eq "" || $ids eq ""} {error "results.json has no run or no check in the form of spec-page.tcl"}
    return [list $commit $ids]
}

# The picture of each check of a list: ID NAME ...
proc pictures::byCheck {list} {
    set of {}
    dict for {name ids} [dict get $list files] {
        foreach id $ids {
            if {[dict exists $of $id]} {error "pictures.txt has two pictures for the check $id"}
            dict set of $id $name
        }
    }
    return $of
}

# The checks of the results that have a picture in OLD and none in NEW.
proc pictures::lost {old new checks} {
    return [lsort [lmap id [dict keys $old] {if {[dict exists $new $id] || ![dict exists $checks $id]} continue; set id}]]
}

# ---- The commands --------------------------------------------------------

proc pictures::pack {folder args} {
    variable largest
    variable url
    set dir [Site $args]
    set out [expr {[dict exists $args -out] ? [dict get $args -out] : [pwd]}]
    if {![dict exists $args -commit]} {error "pack needs -commit REV: the commit of tile57 that drew the pictures"}
    lassign [results $dir] commit checks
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
    if {[lindex $size 0] * 3 != [lindex $size 1] * 4} {error "the pictures are [join $size x]: the page needs 4 to 3"}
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
    set lost {}
    if {[file exists [file join $dir pictures.txt]]} {
        set new {}
        foreach f $files {dict set new [file rootname [file tail $f]] 1}
        set old [readList]
        # A check that the old list names as lost stays in the list.
        foreach id [dict get $old lost] {dict set old files lost$id $id}
        set lost [lost [byCheck $old] $new $checks]
        if {[llength $lost] && !([dict exists $args -lost] && [dict get $args -lost] eq "ok")} {
            error "[llength $lost] checks had a picture and have none now: [join [lrange $lost 0 9]]. Give -lost ok if that is right"
        }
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
    if {[llength $lost]} {append list "lost $lost\n"}
    foreach name [lsort [dict keys $names]] {append list "$name [lsort [dict get $names $name]]\n"}
    spit [file join $dir pictures.txt] $list 0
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
    set old ""
    if {[dict exists $args -base]} {
        catch {set old [exec git -C $root show [dict get $args -base]:docs/static/conformance/pictures.txt]}
    }
    if {![file exists [file join $dir pictures.txt]]} {
        if {$old ne "" && [dict get [parse $old] tile57] eq [lindex [results $dir] 0]} {error "pictures.txt is on [dict get $args -base] and not here, and the last run is the same"}
        return "check-pictures: no pictures"
    }
    lassign [results $dir] commit checks
    set list [readList]
    if {[dict get $list tile57] ne $commit} {error "the pictures are of [dict get $list tile57], and the last run is of $commit: make them again"}
    set of [byCheck $list]
    foreach id [concat [dict keys $of] [dict get $list lost]] {
        if {![dict exists $checks $id]} {error "pictures.txt has the check $id, and results.json does not have it"}
    }
    set out "check-pictures: [dict size $of] of [dict size $checks] checks have a picture"
    if {[dict exists $args -base] && [string trim $old] ne [string trim [slurp [file join $dir pictures.txt] 0]]} {
        if {$old ne ""} {
            set gone [lmap id [lost [byCheck [parse $old]] $of $checks] {if {$id in [dict get $list lost]} continue; set id}]
            if {[llength $gone]} {error "[llength $gone] checks lost their picture, and pictures.txt does not say so: [join [lrange $gone 0 9]]"}
        }
        archive $list
        append out ", and the archive is at the release"
    }
    return $out
}

proc pictures::fetch {args} {
    set dir [Site $args]
    if {![file exists [file join $dir pictures.txt]]} {return "check-pictures: no pictures"}
    set list [readList]
    set files [archive $list [expr {[dict exists $args -from] ? [dict get $args -from] : ""}]]
    set of [byCheck $list]
    set to [file join $dir shots]
    file mkdir $to
    # A picture of another run must not stay beside a result of this one.
    foreach f [glob -nocomplain -directory $to *.webp] {
        if {![dict exists $of [file rootname [file tail $f]]]} {file delete $f}
    }
    dict for {id name} $of {spit [file join $to $id.webp] [dict get $files $name.webp]}
    return "check-pictures: the pictures of [dict size $of] checks in $to"
}

if {[info exists argv0] && [file normalize $argv0] eq [file normalize [info script]]} {
    set verb [lindex $argv 0]
    set rest [lrange $argv 1 end]
    set known [dict create pack {-commit -out -lost -site} check {-base -site} fetch {-from -site}]
    set opts [expr {$verb eq "pack" ? [lrange $rest 1 end] : $rest}]
    set good [expr {[dict exists $known $verb] && [llength $opts] % 2 == 0 && ($verb ne "pack" || [llength $rest])}]
    if {$good} {foreach {k v} $opts {if {$k ni [dict get $known $verb]} {set good 0}}}
    if {!$good} {
        puts stderr "usage: check-pictures.tcl pack FOLDER -commit REV ?-out DIR? ?-lost ok? ?-site DIR?\n       check-pictures.tcl check ?-base REV? ?-site DIR?\n       check-pictures.tcl fetch ?-from ARCHIVE? ?-site DIR?"
        exit 2
    }
    if {[catch {pictures::$verb {*}$rest} out]} {
        puts stderr "check-pictures: $out"
        exit 1
    }
    puts $out
}
