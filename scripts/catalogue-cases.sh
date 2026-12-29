#!/bin/sh
# The real cases of the catalogue page: places on NOAA charts that show
# each symbol, line style, and area pattern. The file is a Tcl script that
# starts as a shell script. It needs tclsh 8.6, curl, and unzip. \
exec tclsh "$0" "$@"
#
#   scripts/catalogue-cases.sh select -catalog DIR ENC_DIR... [-o FILE]
#   scripts/catalogue-cases.sh build [-o OUT] [-cache DIR] [-j N]
#   scripts/catalogue-cases.sh fetch [-cache DIR]
#   scripts/catalogue-cases.sh charts ENC_ROOT OUT
#   scripts/catalogue-cases.sh places [-o OUT] [-catalog DIR] ENC_DIR|INDEX...
#
# select runs rarely, on a machine with a large set of charts. It runs
# `tile57 cases index` on each `.000` under the ENC_DIRs, and picks a small
# set of charts that gives each item up to 5 cases. The pick is a greedy
# weighted set cover: each item needs min(5, its places in all the
# charts), a chart on the US East Coast costs 1 and any other chart costs
# 3, and the chart with the most new places for its cost goes in first
# (ties by name). A chart that adds nothing at the end comes out again.
# DIR is the PortrayalCatalog folder (Symbols, LineStyles, AreaFills): it
# gives the list of the items and the symbols inside each line style and
# pattern. The manifest (default docs/catalogue/cases-manifest.json) lists
# the charts with their edition, update, and zip size, the coverage of
# each item, and each item with no case, with the reason.
#
# build downloads the charts of the manifest from the NOAA ENC site, one
# zip for each chart, into the cache (default $CATALOGUE_CACHE, else
# ~/.cache/tile57-catalogue). A zip that NOAA did not change is not
# downloaded again. It bakes the charts, finds the places of each item,
# and picks 5 cases for each item: on different charts first, with the
# fewest other items near the place. A case is a view of 512 x 384 px at
# the largest zoom of the chart's band, centered on the place. The output
# folder (default zig-out/catalogue) gets one archive for each chart with
# the tiles of its cases, and index.json. A newer NOAA edition is used,
# and the log names each change of edition and of coverage. A change does
# not fail the build.
#
# A symbol that is drawn only inside a line style or a pattern gets the
# cases of that line style or pattern, marked "in": the ID of the
# container.
#
# fetch does only the downloads of build. The docs workflow runs it first,
# and the zips are part of the key of the cases in its cache
# (scripts/docs-parts.sh).
#
# build also copies the source charts of docs/catalogue/inspector-charts.json
# to the output folder, and writes charts.json with the ones that are there.
# The Inspector of the symbology app shows them. charts does only this part,
# from a folder of unpacked charts.
#
# places finds where each item is on a large set of charts, such as all the
# charts of NOAA. The output folder (default zig-out/catalogue) gets the
# folder places/ with text files, one record on a line:
#
#   charts.txt     NAME SCALE WEST SOUTH EAST NORTH
#   items.txt      KIND ID CHARTS VARIANT
#   KIND-ID.txt    NAME COUNT LON LAT
#   coast-LEVEL.txt X0 Y0 X1 Y1 X Y X Y...
#
# A file of an item has one line for each chart and each square of one
# degree: the count of the places there, and one of them. VARIANT is base,
# or the mariner setting without which no chart draws the item. The coast is
# the one of the charts of 1:150,000 or smaller, one line of it on a line of
# the file, after the box around it. X and Y are the place on a web map in
# millionths of the world, and a place west of 0 degrees has an X of 1000000
# more. LEVEL is world, far, middle, or near: the detail is 280, 56, 17, or 5
# of these units, and 280 are 0.1 degrees. It needs an ENC_DIR, because an INDEX has no coast. An INDEX is
# a file with the output of `tile57 cases index --instances`, for a person
# who runs that on many processors. All the charts of NOAA take about 5
# minutes on one processor, and the folder has 20 MB.
#
# With DIR, the PortrayalCatalog folder, items.txt also has each item that
# nothing draws, with 0 charts and the VARIANT norule. Its name is in no
# file of DIR/Rules, in no line style or pattern that a rule uses, and not
# in src/portray, where tile57 draws objects that no rule has.
#
# Environment: TILE57 is the tile57 program (default zig-out/bin/tile57).

set root [file dirname [file dirname [file normalize [info script]]]]
set tile57 [expr {[info exists env(TILE57)] && $env(TILE57) ne "" ? $env(TILE57) : [file join $root zig-out bin tile57]}]
set noaa https://charts.noaa.gov/ENCs
set need 5
# The view of one case, in px.
set viewW 512
set viewH 384

proc die {msg} {puts stderr "catalogue-cases: $msg"; exit 1}
proc log {msg} {puts "catalogue-cases: $msg"; flush stdout}

# ---- the index ------------------------------------------------------------

# Runs `tile57 cases index` on the charts, 40 at a time, and gives the
# lines of its output.
proc runIndex {paths args} {
    global tile57
    set out {}
    for {set i 0} {$i < [llength $paths]} {incr i 40} {
        set chunk [lrange $paths $i [expr {$i + 39}]]
        append out [exec -ignorestderr $tile57 cases index {*}$args {*}$chunk] \n
    }
    split $out \n
}

proc findCells {dirs} {
    set out {}
    foreach d $dirs {
        foreach f [split [exec find -L $d -name *.000] \n] {if {$f ne ""} {lappend out $f}}
    }
    lsort $out
}

# A chart is on the East Coast when the center of its box is in
# 82 W..66 W and 24 N..45.5 N.
proc east {box} {
    lassign $box w s e n
    set lon [expr {($w + $e) / 2.0}]
    set lat [expr {($s + $n) / 2.0}]
    expr {$lon >= -82 && $lon <= -66 && $lat >= 24 && $lat <= 45.5}
}

# ---- the catalogue --------------------------------------------------------

# Gives a dict: items -> list of "kind:ID", refs -> "s:SYM" -> containers.
proc readCatalogue {dir} {
    set items {}
    foreach f [lsort [glob -nocomplain -directory [file join $dir Symbols] *.svg]] {
        lappend items s:[file rootname [file tail $f]]
    }
    set refs [dict create]
    foreach {sub kind} {LineStyles l AreaFills p} {
        foreach f [lsort [glob -nocomplain -directory [file join $dir $sub] *.xml]] {
            set id [file rootname [file tail $f]]
            lappend items $kind:$id
            set ch [open $f]; set x [read $ch]; close $ch
            foreach {- sym} [regexp -all -inline {<symbol reference="([^"]+)"} $x] {
                if {[dict exists $refs s:$sym] && "$kind:$id" in [dict get $refs s:$sym]} continue
                dict lappend refs s:$sym $kind:$id
            }
        }
    }
    if {![llength $items]} {die "no catalogue in $dir: give the PortrayalCatalog folder"}
    dict create items $items refs $refs
}

# The items that no rule and no code of tile57 can draw. A rule can join a
# name from pieces, such as 'CRANES0' .. symbol: each item that begins with
# such a piece counts as drawn. The digits of a depth are joined from
# variables, so SOUNDG and SOUNDS are pieces too.
proc unruled {dir} {
    global root
    set cat [readCatalogue $dir]
    set used [dict create]
    set pieces {SOUNDG SOUNDS}
    foreach f [concat [glob -directory [file join $dir Rules] *.lua] \
            [glob -directory [file join $root src portray] *.zig]] {
        set ch [open $f]; set text [read $ch]; close $ch
        if {[file extension $f] eq ".lua"} {regsub -all -line -- {--.*$} $text {} text}
        foreach word [regexp -all -inline {[A-Za-z0-9_]+} $text] {dict set used $word 1}
        foreach {- piece} [regexp -all -inline {([A-Z]{3,}[0-9]*)['"]\s*\.\.} $text] {lappend pieces $piece}
    }
    set drawn [lmap key [dict get $cat items] {
        set id [string range $key 2 end]
        if {![dict exists $used $id]} {
            set at 0
            foreach piece $pieces {if {[string match $piece* $id]} {set at 1; break}}
            if {!$at} continue
        }
        set key
    }]
    lmap key [dict get $cat items] {
        if {$key in $drawn} continue
        set in 0
        if {[dict exists $cat refs $key]} {
            foreach c [dict get $cat refs $key] {if {$c in $drawn} {set in 1; break}}
        }
        if {$in} continue
        set key
    }
}

# The reason of an item with no case. A display item is drawn by the
# chart display, not by a feature. A variant has a sibling with a case:
# the same letters with other digits. Any other item is absent from the
# NOAA charts.
proc reason {key covered} {
    set id [string range $key 2 end]
    if {[regexp {^(SCALEB|NORTHAR|OVERSC|CHCR|CHRV|EMCHCR|EMCHRV|CURSR|EBLVRM|ERBL|BLKADJ|DNGHIL|QUESMRK|EMQUESM|CHKSYM|NONHODAT|EMNOHO|INDHLT|ARCSLN|EMARCSL|SCLBDY)} $id]} {
        return display-drawn
    }
    regexp {^([A-Z]+)} $id -> stem
    if {[string length $stem] >= 4} {
        set kind [string index $key 0]
        foreach k $covered {
            if {[string index $k 0] eq $kind && [regexp "^.:${stem}\[0-9\]" $k]} {return variant}
        }
    }
    return absent
}

# ---- select ---------------------------------------------------------------

proc select {argv} {
    global need root
    set out [file join $root docs catalogue cases-manifest.json]
    set catalog ""
    set dirs {}
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set a [lindex $argv $i]
        switch -- $a {
            -o {set out [lindex $argv [incr i]]}
            -catalog {set catalog [lindex $argv [incr i]]}
            default {lappend dirs $a}
        }
    }
    if {$catalog eq "" || ![llength $dirs]} {die "use: select -catalog DIR ENC_DIR... ?-o FILE?"}
    set cat [readCatalogue $catalog]
    set U [dict get $cat items]
    set paths [findCells $dirs]
    log "index [llength $paths] charts"
    set meta [dict create]
    set cnt [dict create]
    set total [dict create]
    foreach k $U {dict set total $k 0}
    set skip 0
    foreach line [runIndex $paths] {
        set f [split $line \t]
        switch -- [lindex $f 0] {
            C {
                lassign $f - name ed up scale w s e n
                # A chart in two folders counts one time.
                set skip [dict exists $meta $name]
                if {$skip} continue
                dict set meta $name [list $ed $up $scale [list $w $s $e $n]]
                dict set cnt $name {}
            }
            I {
                if {$skip} continue
                lassign $f - name kind id n
                set k $kind:$id
                if {![dict exists $total $k]} continue
                dict set cnt $name $k $n
                dict incr total $k $n
            }
        }
    }
    set want [dict create]
    foreach k $U {dict set want $k [expr {min($need, [dict get $total $k])}]}
    set have [dict create]
    foreach k $U {dict set have $k 0}
    set chosen {}
    set cells [lsort [dict keys $cnt]]
    while 1 {
        set best ""; set bestScore 0
        foreach c $cells {
            if {[dict exists $have chosen:$c]} continue
            set g 0
            dict for {k n} [dict get $cnt $c] {
                set left [expr {[dict get $want $k] - [dict get $have $k]}]
                if {$left > 0} {incr g [expr {min($n, $left)}]}
            }
            if {$g == 0} continue
            set cost [expr {[east [lindex [dict get $meta $c] 3]] ? 1.0 : 3.0}]
            set sc [expr {$g / $cost}]
            if {$sc > $bestScore} {set best $c; set bestScore $sc}
        }
        if {$best eq ""} break
        lappend chosen $best
        dict set have chosen:$best 1
        dict for {k n} [dict get $cnt $best] {
            dict set have $k [expr {min([dict get $want $k], [dict get $have $k] + $n)}]
        }
    }
    # Take out each chart that adds nothing, the last one first.
    foreach c [lreverse $chosen] {
        set h [dict create]
        foreach d $chosen {
            if {$d eq $c} continue
            dict for {k n} [dict get $cnt $d] {dict incr h $k $n}
        }
        set ok 1
        foreach k $U {
            set got [expr {[dict exists $h $k] ? min($need, [dict get $h $k]) : 0}]
            if {$got < [dict get $want $k]} {set ok 0; break}
        }
        if {$ok} {set chosen [lsearch -all -inline -not -exact $chosen $c]}
    }
    set chosen [lsort $chosen]
    # The coverage of the chosen charts.
    set h [dict create]
    foreach k $U {dict set h $k 0}
    foreach c $chosen {dict for {k n} [dict get $cnt $c] {dict incr h $k $n}}
    set covered [lmap k $U {if {[dict get $h $k] == 0} continue; set k}]
    log "measure the zips of [llength $chosen] charts"
    set rows {}
    set bytes 0
    foreach c $chosen {
        lassign [dict get $meta $c] ed up scale box
        set z [zipSize $c]
        incr bytes $z
        lappend rows [format {    {"name": "%s", "edition": "%s", "update": "%s", "scale": %d, "east": %s, "zip_bytes": %d}} \
            $c $ed $up $scale [expr {[east $box] ? "true" : "false"}] $z]
    }
    set items {}
    set tally [dict create five 0 some 0 contained 0 none 0]
    set none {}
    set refs [dict get $cat refs]
    foreach k $U {
        set n [expr {min($need, [dict get $h $k])}]
        lassign [split $k :] kind id
        if {$n > 0} {
            dict incr tally [expr {$n == $need ? "five" : "some"}]
            lappend items [format {    {"kind": "%s", "id": "%s", "cases": %d}} $kind $id $n]
            continue
        }
        set in ""
        if {[dict exists $refs $k]} {
            foreach c [dict get $refs $k] {
                if {[dict get $h $c] > 0} {set in $c; break}
            }
        }
        if {$in ne ""} {
            dict incr tally contained
            lappend items [format {    {"kind": "%s", "id": "%s", "cases": %d, "in": "%s"}} $kind $id [expr {min($need, [dict get $h $in])}] $in]
            continue
        }
        dict incr tally none
        lappend none [format {    {"kind": "%s", "id": "%s", "reason": "%s"}} $kind $id [reason $k $covered]]
    }
    file mkdir [file dirname $out]
    set ch [open $out w]
    puts $ch "\{"
    puts $ch {  "note": "Written by scripts/catalogue-cases.sh select. The charts come from the NOAA ENC site. Kinds: s symbol, l line style, p pattern.",}
    puts $ch [format {  "need": %d,} $need]
    puts $ch [format {  "items": %d,} [llength $U]]
    puts $ch [format {  "coverage": {"five": %d, "some": %d, "contained": %d, "none": %d},} \
        [dict get $tally five] [dict get $tally some] [dict get $tally contained] [dict get $tally none]]
    puts $ch [format {  "download_bytes": %d,} $bytes]
    puts $ch "  \"charts\": \["
    puts $ch [join $rows ",\n"]
    puts $ch "  \],"
    puts $ch "  \"covered\": \["
    puts $ch [join $items ",\n"]
    puts $ch "  \],"
    puts $ch "  \"uncovered\": \["
    puts $ch [join $none ",\n"]
    puts $ch "  \]"
    puts $ch "\}"
    close $ch
    log "[llength $chosen] charts, [format %.1f [expr {$bytes / 1e6}]] MB of zips; items: [dict get $tally five] with $need cases, [dict get $tally some] with fewer, [dict get $tally contained] inside a line style or pattern, [dict get $tally none] with none"
    log "wrote $out"
}

proc zipSize {cell} {
    global noaa
    set h [exec curl -sIL $noaa/$cell.zip]
    set n 0
    foreach {- v} [regexp -all -inline -nocase {content-length:\s*(\d+)} $h] {set n $v}
    return $n
}

# ---- the manifest ---------------------------------------------------------

# Reads the lines of the manifest that select writes: one object for each
# line.
proc readManifest {path} {
    set ch [open $path]; set text [read $ch]; close $ch
    set charts {}; set items {}
    foreach line [split $text \n] {
        if {[regexp {"name": "([^"]+)", "edition": "([^"]*)", "update": "([^"]*)", "scale": (\d+)} $line -> n e u s]} {
            lappend charts [list $n $e $u $s]
        } elseif {[regexp {"kind": "(.)", "id": "([^"]+)", "cases": (\d+)(?:, "in": "([^"]+)")?} $line -> k id c in]} {
            lappend items [list $k:$id $c $in]
        }
    }
    list $charts $items
}

# ---- pmtiles --------------------------------------------------------------

proc uvarints {bytes} {
    set out {}
    set v 0; set s 0
    binary scan $bytes cu* bs
    foreach b $bs {
        set v [expr {$v | (($b & 0x7f) << $s)}]
        incr s 7
        if {$b < 0x80} {lappend out $v; set v 0; set s 0}
    }
    return $out
}

proc varint {v} {
    set out ""
    while {$v >= 0x80} {
        append out [binary format c [expr {($v & 0x7f) | 0x80}]]
        set v [expr {$v >> 7}]
    }
    append out [binary format c $v]
}

proc unpack {bytes comp} {
    switch -- $comp {
        1 {return $bytes}
        2 {return [zlib gunzip $bytes]}
        default {die "an archive directory with compression $comp"}
    }
}

proc pack {bytes comp} {
    expr {$comp == 2 ? [zlib gzip $bytes] : $bytes}
}

# Reads an archive. Gives a dict: ch (the channel), head (the 127 bytes),
# comp, meta (the raw metadata), and tiles (tile id -> {offset length}).
proc pmOpen {path} {
    set ch [open $path rb]
    set head [read $ch 127]
    if {[string range $head 0 6] ne "PMTiles"} {die "$path is not a PMTiles archive"}
    binary scan $head x8wu8 v
    lassign $v rdo rdl mo ml lo ll dato datl
    binary scan $head x97cu comp
    seek $ch $mo; set meta [read $ch $ml]
    set tiles [dict create]
    set stack [list [list $rdo $rdl]]
    while {[llength $stack]} {
        lassign [lindex $stack end] off len
        set stack [lrange $stack 0 end-1]
        seek $ch $off
        set vs [uvarints [unpack [read $ch $len] $comp]]
        set n [lindex $vs 0]
        set ids [lrange $vs 1 $n]
        set runs [lrange $vs [expr {$n + 1}] [expr {2 * $n}]]
        set lens [lrange $vs [expr {2 * $n + 1}] [expr {3 * $n}]]
        set offs [lrange $vs [expr {3 * $n + 1}] [expr {4 * $n}]]
        set id 0; set prev 0
        for {set i 0} {$i < $n} {incr i} {
            incr id [lindex $ids $i]
            set l [lindex $lens $i]
            set o [lindex $offs $i]
            set o [expr {$o == 0 && $i > 0 ? $prev + [lindex $lens [expr {$i - 1}]] : $o - 1}]
            set prev $o
            set r [lindex $runs $i]
            if {$r == 0} {
                lappend stack [list [expr {$lo + $o}] $l]
            } else {
                for {set j 0} {$j < $r} {incr j} {dict set tiles [expr {$id + $j}] [list [expr {$dato + $o}] $l]}
            }
        }
    }
    dict create ch $ch head $head comp $comp meta $meta tiles $tiles
}

# Writes an archive with the tiles `ids` of the open archive `src`. Gives
# the count of the tiles.
proc pmWrite {src ids path} {
    set ch [dict get $src ch]
    set comp [dict get $src comp]
    set data ""
    set dir {}
    foreach id [lsort -integer -unique $ids] {
        if {![dict exists $src tiles $id]} continue
        lassign [dict get $src tiles $id] off len
        seek $ch $off
        lappend dir [list $id [string length $data] $len]
        append data [read $ch $len]
    }
    set n [llength $dir]
    set raw [varint $n]
    set last 0
    foreach e $dir {append raw [varint [expr {[lindex $e 0] - $last}]]; set last [lindex $e 0]}
    foreach e $dir {append raw [varint 1]}
    foreach e $dir {append raw [varint [lindex $e 2]]}
    set i 0
    foreach e $dir {
        append raw [varint [expr {$i == 0 ? [lindex $e 1] + 1 : 0}]]
        incr i
    }
    set rootDir [pack $raw $comp]
    set meta [dict get $src meta]
    set rdo 127
    set mo [expr {$rdo + [string length $rootDir]}]
    set dato [expr {$mo + [string length $meta]}]
    set head [dict get $src head]
    set fields [binary format wu11 [list $rdo [string length $rootDir] $mo [string length $meta] \
        $dato 0 $dato [string length $data] $n $n $n]]
    set head "[string range $head 0 7]$fields[string range $head 96 end]"
    set out [open $path wb]
    puts -nonewline $out $head$rootDir$meta$data
    close $out
    return $n
}

# The PMTiles id of tile z/x/y: the tiles of the zooms before z, then the
# Hilbert index.
proc tileId {z x y} {
    set acc 0
    for {set i 0} {$i < $z} {incr i} {incr acc [expr {1 << (2 * $i)}]}
    set n [expr {1 << $z}]
    set d 0
    for {set s [expr {$n >> 1}]} {$s > 0} {set s [expr {$s >> 1}]} {
        set rx [expr {($x & $s) > 0}]
        set ry [expr {($y & $s) > 0}]
        incr d [expr {$s * $s * ((3 * $rx) ^ $ry)}]
        if {!$ry} {
            if {$rx} {set x [expr {$n - 1 - $x}]; set y [expr {$n - 1 - $y}]}
            lassign [list $y $x] x y
        }
    }
    expr {$acc + $d}
}

# The world px of lon/lat at zoom z, with 512 px tiles.
proc worldPx {lon lat z} {
    set size [expr {512.0 * (1 << $z)}]
    set x [expr {($lon + 180.0) / 360.0 * $size}]
    set r [expr {$lat * acos(-1) / 180.0}]
    set y [expr {(1.0 - log(tan($r) + 1.0 / cos($r)) / acos(-1)) / 2.0 * $size}]
    list $x $y
}

# The largest zoom of the band of a compilation scale, as the bake uses
# it, at most 16.
proc bandMax {scale} {
    foreach {lim z} {22000 16 90000 13 350000 11 1500000 9} {
        if {$scale > 0 && $scale <= $lim} {return $z}
    }
    if {$scale == 0} {return 13}
    return 7
}

# ---- build ----------------------------------------------------------------

# Downloads each zip of the charts that NOAA changed into the folder zips of
# the cache, and unpacks it into the folder enc.
proc download {charts cache} {
    global noaa
    set zips [file join $cache zips]
    set enc [file join $cache enc]
    file mkdir $zips $enc
    set got 0
    foreach c $charts {
        set name [lindex $c 0]
        set zip [file join $zips $name.zip]
        set args [list -sfL -o $zip.part]
        if {[file exists $zip]} {lappend args -z $zip}
        if {[catch {exec curl {*}$args $noaa/$name.zip} err]} {
            log "download of $name failed: $err"
        } elseif {[file exists $zip.part] && [file size $zip.part] > 0} {
            file rename -force $zip.part $zip
            file delete -force [file join $enc ENC_ROOT $name]
            incr got
        }
        file delete -force $zip.part
        if {![file exists [file join $enc ENC_ROOT $name]] && [file exists $zip]} {
            exec unzip -qo $zip -d $enc
        }
    }
    log "[llength $charts] charts, $got downloaded"
}

proc fetch {argv} {
    global root env
    set cache [expr {[info exists env(CATALOGUE_CACHE)] && $env(CATALOGUE_CACHE) ne "" ? $env(CATALOGUE_CACHE) : [file join $env(HOME) .cache tile57-catalogue]}]
    set manifest [file join $root docs catalogue cases-manifest.json]
    for {set i 0} {$i < [llength $argv]} {incr i} {
        switch -- [lindex $argv $i] {
            -cache {set cache [lindex $argv [incr i]]}
            -manifest {set manifest [lindex $argv [incr i]]}
            default {die "use: fetch ?-cache DIR? ?-manifest FILE?"}
        }
    }
    download [lindex [readManifest $manifest] 0] $cache
}

# The candidates in turns: the first one of each chart, then the second one of
# each chart, and so on.
proc chartsInTurn {cand} {
    set n [dict create]
    set turns {}
    foreach c $cand {
        dict incr n [lindex $c 1]
        lappend turns [list [dict get $n [lindex $c 1]] $c]
    }
    lmap t [lsort -index 0 -integer $turns] {lindex $t 1}
}

# The first $need candidates of each item that the engine really draws with the
# settings of the app. The rules also name an item that the picture does not
# have, such as a digit of a depth below the symbol of a danger. Each case gets
# the place where the item stands in the picture. A withdrawn chart is only for
# an item with no other place.
proc pickDrawn {cands bake} {
    global need
    set cases [dict create]
    set old [dict create]
    dict for {key -} $cands {dict set cases $key {}; dict set old $key {}}
    for {set from 0; set step 8} 1 {incr from $step; set step 40} {
        set ask {}
        dict for {key cand} $cands {
            if {[llength [dict get $cases $key]] >= $need} continue
            foreach c [lrange $cand $from [expr {$from + $step - 1}]] {
                lappend ask [list $key $c [file join $bake [lindex $c 1] [lindex $c 1].pmtiles]]
            }
        }
        if {![llength $ask]} break
        foreach a $ask line [drawnCases $ask $bake] {
            lassign $a key c
            lassign $line n lon lat withdrawn
            if {!$n} continue
            lassign $c clutter name lon0 lat0 variant z
            set c [list $clutter $name $lon $lat $variant $z $lon0 $lat0]
            if {$withdrawn} {
                dict lappend old $key $c
            } elseif {[llength [dict get $cases $key]] < $need && ![shown [dict get $cases $key] $c]} {
                dict lappend cases $key $c
            }
        }
    }
    dict for {key pick} $cases {
        foreach c [dict get $old $key] {
            if {[llength $pick] >= $need} break
            if {![shown $pick $c]} {lappend pick $c}
        }
        dict set cases $key $pick
        if {![llength $pick] && [llength [dict get $cands $key]]} {log "no picture has $key: [llength [dict get $cands $key]] places"}
    }
    return $cases
}

# True when a case of the pick is the same: the same variant, less than 32 px
# away.
proc shown {pick c} {
    lassign $c - name lon lat variant z
    lassign [worldPx $lon $lat $z] x y
    foreach p $pick {
        if {[lindex $p 1] ne $name || [lindex $p 4] ne $variant} continue
        lassign [worldPx [lindex $p 2] [lindex $p 3] $z] px py
        if {hypot($px - $x, $py - $y) < 32} {return 1}
    }
    return 0
}

# Writes the archives: the tiles of the views of each chart. Returns the count
# of the archives, of the tiles, and of the bytes.
proc writeArchives {cases bake out} {
    global viewW viewH
    set tiles [dict create]
    dict for {key pick} $cases {
        foreach c $pick {
            lassign $c - name lon lat variant z lon0 lat0
            # The engine moves the sign of a large area into the view. It reads
            # the sign from the tile of its place in the chart.
            foreach {vlon vlat} [list $lon $lat $lon0 $lat0] {
                lassign [worldPx $vlon $vlat $z] x y
                set x0 [expr {int(floor(($x - $viewW / 2.0) / 512))}]
                set x1 [expr {int(floor(($x + $viewW / 2.0) / 512))}]
                set y0 [expr {int(floor(($y - $viewH / 2.0) / 512))}]
                set y1 [expr {int(floor(($y + $viewH / 2.0) / 512))}]
                for {set tx $x0} {$tx <= $x1} {incr tx} {
                    for {set ty $y0} {$ty <= $y1} {incr ty} {dict lappend tiles $name [tileId $z $tx $ty]}
                }
            }
        }
    }
    set bytes 0
    set ntiles 0
    foreach f [glob -nocomplain -directory $out *.pmtiles] {file delete $f}
    dict for {name ids} $tiles {
        set path [file join $bake $name $name.pmtiles]
        if {![file exists $path]} {log "no archive for $name"; continue}
        set src [pmOpen $path]
        incr ntiles [pmWrite $src $ids [file join $out $name.pmtiles]]
        close [dict get $src ch]
        incr bytes [file size [file join $out $name.pmtiles]]
    }
    list [dict size $tiles] $ntiles $bytes
}

# The chart, the place, and the variant of a case in the index of the rules.
proc indexPlace {c} {
    lassign $c - name - - variant - lon0 lat0
    list $name $lon0 $lat0 $variant
}

# The cases that the archives of OUT do not draw: an item, and the places of the
# index.
proc emptyCases {cases out} {
    set bad [dict create]
    set ask {}
    dict for {key pick} $cases {
        foreach c $pick {lappend ask [list $key $c [file join $out [lindex $c 1].pmtiles]]}
    }
    foreach a $ask line [drawnCases $ask $out] {
        lassign $a key c
        if {![lindex $line 0]} {dict lappend bad $key [indexPlace $c]}
    }
    return $bad
}

# Runs `tile57 cases drawn`. Each question is an item, a case, and an archive.
proc drawnCases {ask dir} {
    global root tile57
    if {![llength $ask]} {return {}}
    if {![llength [info commands ::symbology::cases::settings]]} {
        uplevel #0 [list source [file join $root tools symbology app cases.tcl]]
    }
    set list [file join $dir drawn.txt]
    set ch [open $list w]
    foreach a $ask {
        lassign $a key c path
        lassign $c - name lon lat variant z
        lassign [split $key :] kind id
        # The app draws tiles of 512 px, one zoom level less than its picture.
        set f [list $path $kind $id $lon $lat [expr {$z + 1}]]
        dict for {k v} [symbology::cases::settings $id $variant day] {lappend f $k=$v}
        puts $ch [join $f \t]
    }
    close $ch
    set lines [split [exec $tile57 cases drawn $list] \n]
    file delete $list
    return $lines
}

proc build {argv} {
    global root env noaa tile57 need viewW viewH
    set out [file join $root zig-out catalogue]
    set cache [expr {[info exists env(CATALOGUE_CACHE)] && $env(CATALOGUE_CACHE) ne "" ? $env(CATALOGUE_CACHE) : [file join $env(HOME) .cache tile57-catalogue]}]
    set manifest [file join $root docs catalogue cases-manifest.json]
    set jobs 4
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set a [lindex $argv $i]
        switch -- $a {
            -o {set out [lindex $argv [incr i]]}
            -cache {set cache [lindex $argv [incr i]]}
            -j {set jobs [lindex $argv [incr i]]}
            -manifest {set manifest [lindex $argv [incr i]]}
            default {die "use: build ?-o OUT? ?-cache DIR? ?-j N? ?-manifest FILE?"}
        }
    }
    if {![file executable $tile57]} {die "no program $tile57: run zig build, or set TILE57"}
    lassign [readManifest $manifest] charts items
    set enc [file join $cache enc]
    # 1. Download each zip that NOAA changed, and unpack it.
    download $charts $cache
    # 2. Bake them.
    set bake [file join $cache bake]
    exec -ignorestderr $tile57 bake [file join $enc ENC_ROOT] -o $bake -j $jobs >@ stdout
    # 3. Index the places, and compare each edition with the manifest.
    set paths [findCells [list [file join $enc ENC_ROOT]]]
    set scale [dict create]
    set places [dict create]
    set byCell [dict create]
    set inManifest [dict create]
    foreach c $charts {dict set inManifest [lindex $c 0] [lrange $c 1 2]}
    foreach line [runIndex $paths --instances --max 200] {
        set f [split $line \t]
        switch -- [lindex $f 0] {
            C {
                lassign $f - name ed up sc
                dict set scale $name $sc
                if {[dict exists $inManifest $name] && [dict get $inManifest $name] ne [list $ed $up]} {
                    lassign [dict get $inManifest $name] e u
                    log "$name: edition $e update $u in the manifest, edition $ed update $up from NOAA"
                }
            }
            X {
                lassign $f - name kind id lon lat scamin prim variant
                dict lappend places $kind:$id [list $name $lon $lat $variant]
                dict lappend byCell $name [list $lon $lat]
            }
            F {log "a chart did not index: [join [lrange $f 1 end] { }]"}
        }
    }
    # The clutter of a place: the places of all items in its cell of a
    # grid of 256 px, and in the 8 cells around it.
    set grid [dict create]
    dict for {name pts} $byCell {
        set z [bandMax [dict get $scale $name]]
        foreach p $pts {
            lassign [worldPx {*}$p $z] x y
            dict incr grid "$name [expr {int($x / 256)}] [expr {int($y / 256)}]"
        }
    }
    # 4. Pick the cases.
    set cands [dict create]
    set want [dict create]
    foreach it $items {
        lassign $it key wantN in
        if {$in ne ""} continue
        dict set want $key $wantN
        set cand {}
        foreach p [expr {[dict exists $places $key] ? [dict get $places $key] : {}}] {
            lassign $p name lon lat variant
            set z [bandMax [dict get $scale $name]]
            lassign [worldPx $lon $lat $z] x y
            set gx [expr {int($x / 256)}]; set gy [expr {int($y / 256)}]
            set clutter 0
            foreach dx {-1 0 1} {
                foreach dy {-1 0 1} {
                    set g "$name [expr {$gx + $dx}] [expr {$gy + $dy}]"
                    if {[dict exists $grid $g]} {incr clutter [dict get $grid $g]}
                }
            }
            lappend cand [list $clutter $name $lon $lat $variant $z]
        }
        dict set cands $key [chartsInTurn [lsort -index 0 -integer [lsort -index 2 -real [lsort -index 1 $cand]]]]
    }
    set cases [pickDrawn $cands $bake]
    # 5. The archives. A case that its own archive does not draw gives way to
    # the next candidate.
    file mkdir $out
    foreach pass {1 2 3} {
        set size [writeArchives $cases $bake $out]
        set bad [emptyCases $cases $out]
        if {![dict size $bad]} break
        set again [dict create]
        dict for {key places} $bad {
            dict set again $key [lmap c [dict get $cands $key] {
                if {[lrange $c 1 4] in $places} continue
                set c
            }]
        }
        set cands [dict merge $cands $again]
        if {$pass < 3} {
            set cases [dict merge $cases [pickDrawn $again $bake]]
            continue
        }
        dict for {key places} $bad {
            log "the archives do not show [llength $places] cases of $key"
            dict set cases $key [lmap c [dict get $cases $key] {
                if {[indexPlace $c] in $places} continue
                set c
            }]
        }
    }
    dict for {key pick} $cases {
        set n [dict get $want $key]
        if {[llength $pick] != $n} {log "coverage: $key has [llength $pick] cases, the manifest has $n"}
    }
    # 6. The index.
    set rows {}
    foreach it $items {
        lassign $it key wantN in
        set src [expr {$in eq "" ? $key : $in}]
        set pick [expr {[dict exists $cases $src] ? [dict get $cases $src] : {}}]
        lassign [split $key :] kind id
        set cs {}
        foreach c $pick {
            lassign $c - name lon lat variant z
            lappend cs [format {{"chart": "%s", "archive": "%s.pmtiles", "lon": %.6f, "lat": %.6f, "zoom": %d, "variant": "%s", "source": "Source: NOAA ENC %s"}} \
                $name $name $lon $lat $z $variant $name]
        }
        set inField [expr {$in eq "" ? "" : [format {, "in": "%s"} [string range $in 2 end]]}]
        set kindName [dict get {s symbol l linestyle p pattern} $kind]
        lappend rows [format {  {"kind": "%s", "id": "%s"%s, "cases": [%s]}} $kindName $id $inField [join $cs ", "]]
    }
    set ch [open [file join $out index.json] w]
    puts $ch "\[\n[join $rows ",\n"]\n\]"
    close $ch
    lassign $size narchives ntiles bytes
    log "$narchives archives, $ntiles tiles, [format %.1f [expr {$bytes / 1e6}]] MB in $out"
    inspectorCharts [file join $enc ENC_ROOT] $out
}

# The source charts of the Inspector: a copy of each chart of
# inspector-charts.json, and charts.json with the ones that are there. The
# rules need the features of the source, which an archive does not have. The
# copy is the base file of the edition, with no update.
proc inspectorCharts {enc out} {
    global root
    foreach f [glob -nocomplain -directory $out *.000] {file delete $f}
    set ch [open [file join $root docs catalogue inspector-charts.json]]
    set text [read $ch]
    close $ch
    set rows {}
    set bytes 0
    foreach line [split $text \n] {
        if {![regexp {^\s*(\{"name": "(\w+)".*\}),?$} $line -> row name]} continue
        set src [file join $enc $name $name.000]
        if {![file exists $src]} {log "no source chart $name for the Inspector"; continue}
        file copy -force $src [file join $out $name.000]
        incr bytes [file size $src]
        lappend rows "    $row"
    }
    set ch [open [file join $out charts.json] w]
    puts $ch "\{\n  \"charts\": \[\n[join $rows ",\n"]\n  \]\n\}"
    close $ch
    log "[llength $rows] source charts, [format %.1f [expr {$bytes / 1e6}]] MB in $out"
}

# ---- the places -----------------------------------------------------------

# Reads the lines of an index from the channel CH into the arrays of
# "places". A chart in two files counts one time.
proc readPlaces {ch} {
    upvar 1 box box place place
    set new 0
    while {[gets $ch line] >= 0} {
        set f [split $line \t]
        switch -- [lindex $f 0] {
            C {
                lassign $f - name ed up scale w s e n
                set new [expr {![info exists box($name)]}]
                if {$new} {set box($name) [list $scale $w $s $e $n]}
            }
            X {
                if {!$new} continue
                lassign $f - name kind id lon lat scamin prim variant
                # A plain line, such as "dashed", is no item of the catalogue.
                if {![regexp {^[A-Z][A-Z0-9_]*$} $id]} continue
                set key [list $kind $id $variant]
                set at $name,[expr {int(floor($lon))}],[expr {int(floor($lat))}]
                if {[dict exists $place $key $at]} {
                    lassign [dict get $place $key $at] n lon lat
                    dict set place $key $at [list [expr {$n + 1}] $lon $lat]
                } else {
                    dict set place $key $at [list 1 $lon $lat]
                }
            }
        }
    }
}

# ---- the coast ------------------------------------------------------------

# The lines of the coast, each place from one chart. The charts of 1:FROM come
# first, then the ones of a smaller scale, and then the more detailed ones. A
# chart loses each part of its coast in a square of 0.05 degrees that has the
# coast of an earlier chart, or that is beside one.
proc coastLines {coast from} {
    set all {}
    set taken [dict create]
    set scales [lsort -integer -unique [lmap c $coast {lindex $c 0}]]
    foreach scale [concat [lmap s $scales {if {$s < $from} continue; set s}] \
        [lreverse [lmap s $scales {if {$s >= $from} continue; set s}]]] {
        set now [dict create]
        foreach c $coast {
            if {[lindex $c 0] != $scale} continue
            foreach line [lindex $c 1] {
                set part {}
                foreach {lon lat} $line {
                    set at [expr {int(floor($lon * 20))}],[expr {int(floor($lat * 20))}]
                    if {[dict exists $taken $at]} {
                        if {[llength $part] > 2} {lappend all $part}
                        set part {}
                        continue
                    }
                    dict set now $at 1
                    lappend part $lon $lat
                }
                if {[llength $part] > 2} {lappend all $part}
            }
        }
        dict for {at -} $now {
            lassign [split $at ,] i j
            foreach di {-1 0 1} {foreach dj {-1 0 1} {dict set taken [expr {$i + $di}],[expr {$j + $dj}] 1}}
        }
    }
    return $all
}

# Joins the lines that meet end to end. A chart has a new line at each
# change of an attribute.
proc joinLines {lines} {
    set ends [dict create]
    set n 0
    foreach l $lines {
        set line($n) $l
        dict lappend ends [lrange $l 0 1] $n
        dict lappend ends [lrange $l end-1 end] $n
        incr n
    }
    set out {}
    for {set i 0} {$i < $n} {incr i} {
        if {![info exists line($i)]} continue
        set l $line($i)
        unset line($i)
        foreach side {end start} {
            while 1 {
                set at [expr {$side eq "end" ? [lrange $l end-1 end] : [lrange $l 0 1]}]
                set next [lsearch -inline -not -exact [lmap k [dict get $ends $at] {expr {[info exists line($k)] ? $k : ""}}] ""]
                if {$next eq ""} break
                set m $line($next)
                unset line($next)
                if {([lrange $m 0 1] eq $at) != ($side eq "end")} {
                    set turned {}
                    foreach {lat lon} [lreverse $m] {lappend turned $lon $lat}
                    set m $turned
                }
                if {$side eq "end"} {
                    lappend l {*}[lrange $m 2 end]
                } else {
                    set l [concat $m [lrange $l 2 end]]
                }
            }
        }
        lappend out $l
    }
    return $out
}

# The line with fewer points: none that it loses is more than TOL off. An
# island smaller than TOL gives "".
proc thinLine {line tol} {
    set x {}
    set y {}
    set px -9999
    set py -9999
    foreach {a b} $line {
        if {hypot($a - $px, $b - $py) < $tol / 4.0} continue
        lappend x [set px $a]
        lappend y [set py $b]
    }
    set last [expr {[llength $x] - 1}]
    if {$last < 1} {return ""}
    set keep [dict create 0 1 $last 1]
    set todo [list 0 $last]
    set long 0
    while {[llength $todo]} {
        set b [lindex $todo end]
        set a [lindex $todo end-1]
        set todo [lrange $todo 0 end-2]
        set ax [lindex $x $a]
        set ay [lindex $y $a]
        set dx [expr {[lindex $x $b] - $ax}]
        set dy [expr {[lindex $y $b] - $ay}]
        set size [expr {hypot($dx, $dy)}]
        set most $tol
        set at -1
        for {set i [expr {$a + 1}]} {$i < $b} {incr i} {
            set ex [expr {[lindex $x $i] - $ax}]
            set ey [expr {[lindex $y $i] - $ay}]
            # The ends of an island are one place, and have no line between them.
            set d [expr {$size < $tol ? hypot($ex, $ey) : abs($ex * $dy - $ey * $dx) / $size}]
            if {$d > $most} {
                set most $d
                set at $i
            }
        }
        if {$at < 0} {
            set long [expr {max($long, $size)}]
            continue
        }
        dict set keep $at 1
        lappend todo $a $at $at $b
    }
    if {$long < $tol} {return ""}
    set out {}
    foreach i [lsort -integer [dict keys $keep]] {
        lappend out [expr {round([lindex $x $i])}] [expr {round([lindex $y $i])}]
    }
    return $out
}

# A place in millionths of the world.
proc worldPlace {lon lat} {
    list [expr {($lon / 360.0 + 0.5 + ($lon < 0)) * 1e6}] \
        [expr {(0.5 - log(tan(0.7853981634 + $lat * 0.0087266463)) / 6.283185307) * 1e6}]
}

# Writes the four files of the coast. PATHS are the charts, and BOX has their
# scale.
proc writeCoast {dir paths boxName} {
    global tile57
    upvar 1 $boxName box
    set coast {}
    foreach path $paths {
        set name [file rootname [file tail $path]]
        if {![info exists box($name)] || [lindex $box($name) 0] < 150000} continue
        set lines {}
        if {[catch {exec -ignorestderr $tile57 features $path COALNE 2>/dev/null} json]} {
            log "no coast of $name: [lindex [split $json \n] end]"
            continue
        }
        foreach {- points} [regexp -all -inline {"type":"LineString","coordinates":\[(\[[^a-z]*\])\]} $json] {
            lappend lines [string map {\[ {} \] {} , { }} $points]
        }
        if {[llength $lines]} {lappend coast [list [lindex $box($name) 0] $lines]}
    }
    foreach {level from tol} {world 600000 280 far 600000 56 middle 150000 17 near 150000 5} {
        set ch [open [file join $dir coast-$level.txt] w]
        foreach line [joinLines [coastLines $coast $from]] {
            set line [thinLine [concat {*}[lmap {lon lat} $line {worldPlace $lon $lat}]] $tol]
            if {$line eq ""} continue
            set xs [lsort -integer [lmap {x y} $line {set x}]]
            set ys [lsort -integer [lmap {x y} $line {set y}]]
            puts $ch "[lindex $xs 0] [lindex $ys 0] [lindex $xs end] [lindex $ys end] $line"
        }
        close $ch
    }
}

proc places {argv} {
    global root tile57
    set out [file join $root zig-out catalogue]
    set dirs {}
    set files {}
    set catalog ""
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set a [lindex $argv $i]
        if {$a eq "-o"} {
            set out [lindex $argv [incr i]]
        } elseif {$a eq "-catalog"} {
            set catalog [lindex $argv [incr i]]
        } elseif {[file isdirectory $a]} {
            lappend dirs $a
        } elseif {[file isfile $a]} {
            lappend files $a
        } else {
            die "no folder of charts and no index: $a"
        }
    }
    if {![llength $dirs] && ![llength $files]} {die "use: places ?-o OUT? ?-catalog DIR? ENC_DIR|INDEX..."}
    set idle [expr {$catalog eq "" ? {} : [unruled $catalog]}]
    array set box {}
    set paths {}
    set place [dict create]
    foreach f $files {
        set ch [open $f]
        readPlaces $ch
        close $ch
    }
    if {[llength $dirs]} {
        set paths [findCells $dirs]
        log "index [llength $paths] charts"
        for {set i 0} {$i < [llength $paths]} {incr i 40} {
            set ch [open [list | $tile57 cases index --instances {*}[lrange $paths $i [expr {$i + 39}]] 2>@stderr]]
            readPlaces $ch
            close $ch
        }
    }
    set dir [file join $out places]
    file delete -force $dir
    file mkdir $dir
    set ch [open [file join $dir charts.txt] w]
    foreach name [lsort [array names box]] {puts $ch "$name $box($name)"}
    close $ch
    set words {s symbol l linestyle p pattern}
    set items {}
    foreach key [lsort [dict keys $place]] {
        lassign $key kind id variant
        # The base display comes first, then the setting with the most places.
        dict lappend items [list $kind $id] $variant
    }
    set index [open [file join $dir items.txt] w]
    dict for {item variants} $items {
        lassign $item kind id
        if {"base" in $variants} {
            set variant base
        } else {
            set variant [lindex [lsort -integer -decreasing -index 1 \
                [lmap v $variants {list $v [dict size [dict get $place [list $kind $id $v]]]}]] 0 0]
        }
        set all [dict get $place [list $kind $id $variant]]
        set word [dict get $words $kind]
        set charts [dict create]
        set ch [open [file join $dir $word-$id.txt] w]
        foreach at [lsort [dict keys $all]] {
            set name [lindex [split $at ,] 0]
            dict set charts $name 1
            lassign [dict get $all $at] n lon lat
            puts $ch "$name $n [format %.5f $lon] [format %.5f $lat]"
        }
        close $ch
        puts $index "$word $id [dict size $charts] $variant"
    }
    foreach key $idle {
        lassign [split $key :] kind id
        if {![dict exists $items [list $kind $id]]} {puts $index "[dict get $words $kind] $id 0 norule"}
    }
    close $index
    if {$paths ne ""} {
        log "the coast"
        writeCoast $dir $paths box
    }
    log "[dict size $items] items on [array size box] charts in $dir"
}

switch -- [lindex $argv 0] {
    select {select [lrange $argv 1 end]}
    build {build [lrange $argv 1 end]}
    fetch {fetch [lrange $argv 1 end]}
    charts {inspectorCharts {*}[lrange $argv 1 2]}
    places {places [lrange $argv 1 end]}
    default {die "use: catalogue-cases.sh select|build|fetch|charts|places ..."}
}
