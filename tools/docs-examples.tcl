# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Runs the examples of the docs pages for programs, in the order of each
# page, as a reader does: from an empty folder, with the sample chart.
#
#   tclsh tools/docs-examples.tcl ?-zig ZIG? ?-page NAME? ?-keep?
#
# The check needs the build of `zig build` in zig-out/. A page whose tools
# are not on this machine skips, and the output names the tool. The pages
# with JavaScript need `zig build wasm-engine` too. With -zig ZIG, the pages
# with a Zig program also run: ZIG can be a command with arguments. With
# -page, only the pages whose path has NAME run. The examples run in
# zig-out/docs-examples/, and -keep leaves the files there.
#
# The rules of a page:
#
# - A code block after a line "`NAME`:" is the file NAME. The check writes it.
# - A block `sh` runs with `sh -e`. Each command must give 0. The folder and
#   the variables of a block stay for the next block of the page.
# - A block `console` has lines `$ COMMAND` and the output of each command.
#   A command must give 0, and its output must be the same. A line `...`
#   matches any lines, and `...` in a line matches any text. A count of
#   bytes, a time in ms, and a version match any number.
# - Each other block is a fragment. The check does not run it, and prints the
#   count of the fragments.
# - The table skip below has the blocks that do not run, with the reason. An
#   entry of the table that matches no block is a fault.

set ROOT [file dirname [file dirname [file normalize [info script]]]]
set ZIG ""
set only ""
set keep 0
for {set i 0} {$i < [llength $argv]} {incr i} {
    switch -- [lindex $argv $i] {
        -zig { set ZIG [lindex $argv [incr i]] }
        -page { set only [lindex $argv [incr i]] }
        -keep { set keep 1 }
        default { puts "usage: docs-examples.tcl ?-zig ZIG? ?-page NAME? ?-keep?"; exit 2 }
    }
}

# page -> the tools that its examples need. `wasm` is the engine module of
# `zig build wasm-engine`, and `zig` is the option -zig.
set pages {
    docs/docs/installation.md      {}
    docs/docs/getting-started.md   {}
    docs/docs/zig-api.md           {zig}
    docs/docs/c-api.md             {cc}
    docs/docs/guides/c-program.md  {cc}
    docs/docs/guides/bindings.md   {go node wasm}
    docs/docs/guides/embed.md      {cc}
    docs/docs/guides/web-map.md    {go curl}
    docs/docs/api/render.md        {cc}
    docs/docs/api/style.md         {cc}
    docs/docs/wasm.md              {node wasm}
    bindings/go/README.md          {go}
    bindings/js/README.md          {node wasm}
}

# The blocks that do not run: the page, a pattern of the block, the reason.
set skip {
    docs/docs/installation.md     {brew install *}            {installs a program}
    docs/docs/installation.md     {*tile57_${version}_*}      {installs a program}
    docs/docs/installation.md     {*sudo install *}           {installs a program}
    docs/docs/installation.md     {xattr *}                   {macOS only}
    docs/docs/installation.md     {git clone *}               {the check runs in a build of the checkout}
    docs/docs/guides/c-program.md {*releases/download*}       {the check gives the build of the checkout}
    docs/docs/guides/bindings.md  {git clone *}               {the check runs in a build of the checkout}
    docs/docs/guides/bindings.md  {cd /path/to/tile57?zig *}  {the check runs in a build of the checkout}
    docs/docs/wasm.md             {git clone *}               {the check runs in a build of the checkout}
    docs/docs/wasm.md             {*python3 -m http.server*}  {a server for a browser}
    bindings/go/README.md         {git clone *}               {the check runs in a build of the checkout}
    bindings/js/README.md         {git clone *}               {the check runs in a build of the checkout}
}

# The blocks that run a server: the page and a pattern. The server runs to
# the end of the page.
set serve {
    docs/docs/guides/web-map.md {*go run .*}
}

set SAMPLE {curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000}

proc slurp {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set t [read $f]
    close $f
    return $t
}

proc spit {path text} {
    file mkdir [file dirname $path]
    set f [open $path w]
    fconfigure $f -encoding utf-8
    puts -nonewline $f $text
    close $f
}

# The code blocks of a page: a list of {LINE LANG NAME TEXT}. NAME is the
# name of the file, or "".
proc blocks {text} {
    set out {}
    set in 0
    set n 0
    set last ""
    foreach line [split $text \n] {
        incr n
        if {!$in} {
            if {[regexp {^( *)```(\w*)\s*$} $line -> pad lang]} {
                set in 1
                set at $n
                set body {}
                set name ""
                regexp {^\s*`([^`\s]+)`(?:, [^:]*)?:$} $last -> name
            } elseif {[string trim $line] ne ""} {
                set last $line
            }
        } elseif {[regexp {^ *```\s*$} $line]} {
            set in 0
            set last ""
            lappend out [list $at $lang $name [join $body \n]\n]
        } else {
            lappend body [string range $line [string length $pad] end]
        }
    }
    return $out
}

# A pattern of [string match] for one line of an expected output.
proc linePat {line} {
    set p [string map {\\ \\\\ * \\* ? \\? \[ \\\[ \] \\\]} $line]
    regsub -all {\.\.\.} $p * p
    regsub -all {\d[\d,]* bytes} $p {* bytes} p
    regsub -all {\d+(\.\d+)? ms} $p {* ms} p
    regsub -all {\d+\.\d+\.\d+(-dev)?} $p * p
    return $p
}

# 1 when the lines GOT match the lines WANT.
proc same {want got} {
    if {![llength $want]} { return [expr {![llength $got]}] }
    set w [lindex $want 0]
    if {[string trim $w] eq "..."} {
        for {set i 0} {$i <= [llength $got]} {incr i} {
            if {[same [lrange $want 1 end] [lrange $got $i end]]} { return 1 }
        }
        return 0
    }
    if {![llength $got] || ![string match [linePat $w] [lindex $got 0]]} { return 0 }
    return [same [lrange $want 1 end] [lrange $got 1 end]]
}

# Runs SCRIPT with sh in the folder and with the variables of the page.
# Gives the exit code and the output.
proc shell {script} {
    global cwd vars work ROOT SAMPLE port
    set script [string map [list $SAMPLE "cp '$ROOT/bindings/go/testdata/US5MD1MC.000' ." \
        /path/to/tile57 $ROOT localhost:8080 localhost:$port] $script]
    set pre "cd '$cwd'\n"
    foreach v $vars { append pre $v \n }
    set at [file join $work .cwd]
    set code [catch {exec sh -e -c "$pre$script\npwd > '$at'" </dev/null 2>@1} out]
    if {!$code} {
        set cwd [string trim [slurp $at]]
        foreach line [split $script \n] {
            if {[regexp {^(export )?[A-Za-z_]\w*=\S*$} $line]} { lappend vars $line }
        }
    }
    return [list $code $out]
}

# The commands of a block `console`: a list of {COMMAND LINES}.
proc sessions {text} {
    set out {}
    set cmd ""
    set lines {}
    set more 0
    foreach line [split [string trimright $text \n] \n] {
        if {$more} {
            append cmd \n $line
        } elseif {[string match {$ *} $line]} {
            if {$cmd ne ""} { lappend out [list $cmd $lines] }
            set cmd [string range $line 2 end]
            set lines {}
        } else {
            lappend lines $line
            continue
        }
        set more [string match {*\\} $line]
    }
    if {$cmd ne ""} { lappend out [list $cmd $lines] }
    return $out
}

proc fault {at what} {
    global faults page
    puts "$page:$at: $what"
    incr faults
}

# The key of TABLE (rows of WIDTH) that names PAGE and matches TEXT, or -1.
proc row {table width page text} {
    set i 0
    foreach r [rows $table $width] {
        if {[lindex $r 0] eq $page && [string match [lindex $r 1] $text]} { return $i }
        incr i
    }
    return -1
}

proc rows {table width} {
    set out {}
    for {set i 0} {$i < [llength $table]} {incr i $width} {
        lappend out [lrange $table $i [expr {$i + $width - 1}]]
    }
    return $out
}

proc freePort {} {
    set s [socket -server {apply {args {}}} -myaddr 127.0.0.1 0]
    set p [lindex [fconfigure $s -sockname] 2]
    close $s
    return $p
}

# --- The run ---

set lib [lindex [glob -nocomplain -directory [file join $ROOT zig-out lib] libtile57.a tile57.lib] 0]
# The full path: the wrapper `zig` of a page is first in its PATH, so the bare
# name in the wrapper would start the wrapper again.
if {$ZIG ne ""} {
    if {[catch {exec sh -c "command -v [lindex $ZIG 0]"} path]} {
        puts "no program [lindex $ZIG 0]"
        exit 1
    }
    set ZIG [lreplace $ZIG 0 0 $path]
}
if {$lib eq "" || ![file exists [file join $ROOT zig-out bin tile57]]} {
    puts "no build in zig-out/: run `zig build` first"
    exit 1
}
set top [file join $ROOT zig-out docs-examples]
file delete -force $top

# The folder of a release, made from the build: bin/, include/, and lib/.
set rel [file join $top tile57]
file mkdir $rel
file link -symbolic [file join $rel bin] [file join $ROOT zig-out bin]
file link -symbolic [file join $rel lib] [file join $ROOT zig-out lib]
file link -symbolic [file join $rel include] [file join $ROOT include]
set env(PATH) "[file join $rel bin]:$env(PATH)"
set env(TILE57) $rel
set env(no_proxy) localhost,127.0.0.1
# One cache for the Zig program of a page and for the checkout, so that only
# the first run compiles the engine for it.
if {![info exists env(ZIG_LOCAL_CACHE_DIR)]} { set env(ZIG_LOCAL_CACHE_DIR) [file join $ROOT .zig-cache] }

set faults 0
set used {}
set ran 0
set fragments 0
foreach {page needs} $pages {
    if {$only ne "" && [string first $only $page] < 0} { continue }
    set missing {}
    foreach n $needs {
        switch -- $n {
            zig { set ok [expr {$ZIG ne ""}] }
            wasm { set ok [file exists [file join $ROOT zig-out bin tile57-engine.wasm]] }
            default { set ok [expr {![catch {exec sh -c "command -v $n"}]}] }
        }
        if {!$ok} { lappend missing $n }
    }
    set list [blocks [slurp [file join $ROOT $page]]]
    foreach b $list {
        set i [row $skip 3 $page [lindex $b 3]]
        if {$i >= 0 && [lindex $b 1] in {sh console}} { dict set used $i 1 }
    }
    if {[llength $missing]} {
        puts "skip: $page (no [join $missing {, }])"
        continue
    }
    set work [file join $top [string map {/ - .md ""} $page]]
    file mkdir $work
    set cwd $work
    set vars {}
    set port [freePort]
    set server ""
    set count 0
    set before $faults
    if {"zig" in $needs} {
        # The checkout in place of the fetched package.
        spit [file join $work zig] "#!/bin/sh\nexec $ZIG \"\$@\"\n"
        file attributes [file join $work zig] -permissions 0755
        # The packages of the checkout, so that the check needs no network.
        if {[file isdirectory [file join $ROOT zig-pkg]]} {
            file link -symbolic [file join $work zig-pkg] [file join $ROOT zig-pkg]
        }
        lappend vars "PATH='$work':\"\$PATH\""
    }
    foreach b $list {
        lassign $b at lang name text
        if {$name ne ""} {
            spit [file join $cwd $name] [string map [list /path/to/tile57 $ROOT localhost:8080 localhost:$port] $text]
            continue
        }
        if {$lang ni {sh console}} {
            if {$lang ne "text"} { incr fragments }
            continue
        }
        if {[row $skip 3 $page $text] >= 0} { continue }
        # A block that goes to the checkout ends there. The next block runs in
        # the folder of the page again, so that no file goes into the checkout.
        set here $cwd
        if {[string match {*zig fetch --save *} $text]} {
            # The checkout in place of the release: a dependency with a path.
            regsub -line {^zig fetch .*$} $text "" first
            lassign [shell $first] code out
            incr count
            if {$code} { fault $at "the command fails:\n$first$out"; break }
            set zon [file join $cwd build.zig.zon]
            set up [string repeat ../ [llength [file split [string range $cwd [string length $ROOT/] end]]]]
            spit $zon [string map [list "    .paths" "    .dependencies = .{ .tile57 = .{ .path = \"$up\" } },\n    .paths"] [slurp $zon]]
            continue
        }
        if {[row $serve 2 $page $text] >= 0} {
            # The build first, so that the wait below is only for the start.
            set all [split [string trim $text] \n]
            lassign [shell [join [lrange $all 0 end-1] \n]\ngo\ build\ -o\ .server\ .] code out
            if {$code} { fault $at "the server does not build:\n$out"; break }
            set server [exec sh -c "cd '$cwd' && exec ./.server" >& [file join $work .server.log] &]
            for {set i 0} {$i < 100} {incr i} {
                if {![catch {socket localhost $port} s]} { close $s; break }
                after 100
            }
            incr count
            continue
        }
        if {$lang eq "sh"} {
            lassign [shell $text] code out
            incr count
            if {$code} { fault $at "the command fails:\n$text$out"; break }
            if {[string match {cd /path/to/tile57*} $text]} { set cwd $here }
            continue
        }
        set bad 0
        foreach s [sessions $text] {
            lassign $s cmd want
            lassign [shell $cmd] code out
            incr count
            set got [expr {$out eq "" ? {} : [split $out \n]}]
            if {$code} {
                fault $at "the command fails: $cmd\n$out"
                set bad 1
                break
            }
            if {![same $want $got]} { fault $at "another output: $cmd\n--- the page\n[join $want \n]\n--- the command\n$out" }
        }
        if {$bad} { break }
    }
    if {$server ne ""} { catch {exec kill $server} }
    incr ran $count
    if {$faults == $before} { puts "ok: $page ($count commands)" }
}
if {$only eq ""} {
    set i 0
    foreach r [rows $skip 3] {
        if {![dict exists $used $i]} {
            puts "the table skip matches no block: [lrange $r 0 1]"
            incr faults
        }
        incr i
    }
}
if {!$keep && !$faults} { file delete -force $top }
if {$faults} {
    puts "$faults faults in the examples of the docs. The files are in $top"
    exit 1
}
puts "ok: $ran commands run, $fragments fragments do not"
