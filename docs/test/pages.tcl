# Checks each example and each name on the pages against the source, so that no
# page tells of a thing that is gone:
#
#     tclsh docs/test/pages.tcl ?PAGE ...?
#     tclsh docs/test/pages.tcl -run PAGE
#
# It prints a line for each fault, PAGE:LINE and what is wrong, and ends with an
# error when there is one. The listings in C need Zig.
#
#   c       A listing compiles against include/tile57.h. Lines from inside of a
#           function get one around them, and a name that the reader has to
#           bring, such as draw(), can be missing. A type or a function that a
#           page shows is the one of the header, word for word but the comments.
#           A listing with charttable.h needs the folder of that header in the
#           variable CHARTTABLE_INCLUDE. Without it, a line names the listing.
#   sh      Each command and option of tile57 has its entry in docs/reference,
#           and each `zig build STEP` and -D option is in build.zig.
#   names   Each tile57_NAME and TILE57_NAME, and each path of the repository,
#           is in the source.
#
# The listings in Zig, Go, and JavaScript do not compile here: only their names
# are looked up. A page can name a thing that is not in the repository on purpose:
# add it to `absent` below.
#
# With -run, the page is walked as a reader does it, in an empty folder, with the
# program and the library of zig-out. A word after the language of a listing says
# what to do. The site does not show it:
#
#   ```sh have=PATH        Copy this file of the repository, and do not run the
#                          commands that get it.
#   ```c title="NAME"      Write the listing to this file. The site shows the name.
#   ```sh run              Run the commands. One that fails is a fault. In a
#                          console listing, those are the lines after "$ ", and
#                          the other lines are what it prints, in this order. A
#                          number can be any, and "..." stands for any lines.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
cd $root

proc read_file {path} { set c [open $path]; fconfigure $c -encoding utf-8; set t [read $c]; close $c; return $t }
proc write_file {path text} { set c [open $path w]; fconfigure $c -encoding utf-8; puts -nonewline $c $text; close $c }

# The pictures of the checks are in a release, not in git.
set absent {docs/static/conformance/shots/ID.webp}

fconfigure stdout -encoding utf-8
set faults 0
proc fault {page line text} { incr ::faults; puts "$page:$line: $text" }
set work [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] tile57-pages-[pid]]

# ---- the source that the names are looked up in ----

set files {}
foreach f [split [exec git ls-files] \n] { dict set files $f 1 }
proc source_text {} {
    if {![info exists ::source]} {
        set ::source ""
        foreach f [dict keys $::files] {
            if {[string match docs/docs/* $f] || [string match docs/test/* $f] || [string match changes/* $f] || ![file isfile $f]} continue
            if {[file extension $f] ni {.zig .h .c .go .js .mjs .tcl .sh .yml .zon}} continue
            append ::source [read_file $f] \n
        }
    }
    return $::source
}
proc known {word} {
    if {![info exists ::known($word)]} { set ::known($word) [expr {[string first $word [source_text]] >= 0}] }
    return $::known($word)
}
# A folder counts by the files in it.
proc is_path {path} {
    set path [string trimright $path /]
    if {[dict exists $::files $path]} { return 1 }
    foreach f [dict keys $::files] { if {[string match $path/* $f] || [string match $path $f]} { return 1 } }
    return 0
}
# The steps and the options of build.zig, and those of Zig itself.
proc build_names {} {
    if {![info exists ::build]} {
        set ::build {install uninstall -Dtarget -Dcpu -Doptimize}
        set text [read_file build.zig]
        foreach {- name} [regexp -all -inline {\.step\("([^"]+)"} $text] { lappend ::build $name }
        foreach {- name} [regexp -all -inline {\.option\([^"]*?"([^"]+)"} $text] { lappend ::build -D$name }
    }
    return $::build
}
# The entry of each command of the program in the reference: name -> its text.
proc entries {} {
    if {![info exists ::entries]} {
        set ::entries {}
        foreach f [glob docs/reference/cli-*.tcl] {
            foreach one [lrange [split [string map [list "\ncommand " \u0001] \n[read_file $f]] \u0001] 1 end] {
                if {[regexp {^\{tile57 ([^\s\}]+)} $one -> name]} { dict set ::entries $name $one }
            }
        }
    }
    return $::entries
}

# ---- one page ----

# The parts of a page: {kind line text around}, with the kind "prose" or the
# language of a listing, and what the words after the language say: {what path}.
proc parts {body} {
    set out {}; set kind prose; set at 1; set text ""; set around {}; set n 0; set indent ""
    foreach line [split $body \n] {
        incr n
        if {$kind eq "prose"} {
            if {[regexp {^( *)```(\S*)(.*)} $line -> indent lang words]} {
                lappend out [list prose $at $text {}]
                set around {}
                if {[regexp {\mhave=(\S+)} $words -> path]} { set around [list have $path] }
                if {[regexp {\mtitle="([^"]+)"} $words -> path]} { set around [list file $path] }
                if {[regexp {\mrun\M} $words]} { set around {run ""} }
                set kind [expr {$lang eq "" ? "plain" : $lang}]; set at [expr {$n + 1}]; set text ""
                continue
            }
        } elseif {[string trim $line] eq "```"} {
            lappend out [list $kind $at $text $around]
            set kind prose; set at [expr {$n + 1}]; set text ""
            continue
        } elseif {[string first $indent $line] == 0} {
            set line [string range $line [string length $indent] end]
        }
        append text $line \n
    }
    lappend out [list $kind $at $text {}]
    return $out
}

proc check_names {page line text} {
    foreach row [split $text \n] {
        foreach word [regexp -all -inline {\m(?:tile57_[a-z0-9_]+|TILE57_[A-Z0-9_]+)\M} $row] {
            if {$word ni $::absent && ![known $word]} { fault $page $line "$word is not in the source" }
        }
        foreach {- path} [regexp -all -inline {(?:^|[\s`("'=])((?:src|include|tools|scripts|tests|docs|bindings|vendor|examples)/[A-Za-z0-9_./*-]*[A-Za-z0-9_/*])} $row] {
            if {$path in $::absent} continue
            if {![is_path $path]} { fault $page $line "$path is not in the repository" }
        }
        incr line
    }
}

# The commands of a listing: {line command ...}. A line that ends with a
# backslash goes on in the next one. In a console listing only "$ " begins one.
proc commands {kind line text} {
    set out {}; set part ""; set from $line
    foreach row [split $text \n] {
        if {$part eq ""} {
            set from $line
            if {$kind eq "console" && ![regsub {^\s*\$ } $row "" row]} { incr line; continue }
        }
        incr line
        if {[regexp {^(.*)\\$} $row -> begin]} { append part $begin " "; continue }
        append part $row
        regsub {(^|\s)#.*} $part "" part
        if {[string trim $part] ne ""} { lappend out $from [string trim $part] }
        set part ""
    }
    return $out
}

proc check_shell {page kind line text} {
    foreach {n row} [commands $kind $line $text] {
        foreach {- args} [regexp -all -inline {\mzig build(?=\s|$)([^|&;>]*)} $row] {
            foreach arg $args {
                if {$arg eq "--"} break
                if {![regexp {^(-D[a-z0-9_-]+|[a-z][a-z0-9-]*$)} $arg name]} continue
                if {$name ni [build_names]} { fault $page $n "zig build has no $name" }
            }
        }
        foreach {- name args} [regexp -all -inline {(?:^|[|&;(]|/bin/)\s*(?:\S*/)?tile57\s+([a-z][a-z0-9-]*)([^|&;>]*)} $row] {
            if {![dict exists [entries] $name]} { fault $page $n "tile57 has no command $name"; continue }
            foreach arg $args {
                if {![regexp {^-[a-z-]+$} $arg]} continue
                if {![regexp -- "(?:^|\[^a-z-])$arg\(?!\[a-z-])" [dict get [entries] $name]]} { fault $page $n "tile57 $name has no option $arg" }
            }
        }
    }
}

# ---- the listings in C ----

# What a listing from inside of a function reads and does not declare.
set given {
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "tile57.h"
extern tile57_chart *chart; extern tile57_compose *compose; extern tile57_mariner mariner;
extern double lon, lat, zoom, density; extern uint32_t w, h; extern tile57_error err;
}
# C with no comments and no more white space than it needs, and with one name for
# each type: "float x, y;" is "float x;float y;".
proc bare {text} {
    regsub -all {//[^\n]*} $text " " text
    regsub -all {/\*.*?\*/} $text " " text
    regsub -all {\s+} $text " " text
    regsub -all { ?([^A-Za-z0-9_ ]) ?} $text {\1} text
    while {[regsub -all {([;\{])([a-z0-9_]+) (\w+),(\w+)([,;])} $text {\1\2 \3;\2 \4\5} text]} {}
    return [string map {",\}" "\}"} $text]
}
# The declarations of a listing, each to its semicolon.
proc declarations {text} {
    set out {}; set one ""; set deep 0
    foreach c [split [bare $text] ""] {
        append one $c
        if {$c eq "\{"} { incr deep } elseif {$c eq "\}"} { incr deep -1 } elseif {$c eq ";" && !$deep} { lappend out $one; set one "" }
    }
    return $out
}
proc is_declaration {text} {
    regsub -all -line {^#.*$} $text "" text
    foreach one [declarations $text] {
        if {![regexp {^typedef |^(?:const )?(?:void|char|size_t|tile57_status)[ *]+tile57_[a-z0-9_]+\((?:void|(?:const )?[a-z0-9_]+[ *])} $one]} { return 0 }
    }
    return 1
}
set listings {}
proc check_c {page line text} {
    if {[is_declaration $text]} {
        if {![info exists ::header]} { regsub -all -line {^#.*$} [read_file include/tile57.h] "" h; set ::header [bare $h] }
        regsub -all -line {^#.*$} $text "" text
        foreach one [declarations $text] {
            if {[string first $one $::header] >= 0} continue
            if {![regexp {(tile57_[a-z0-9_]+)\(} $one -> name]} { regexp {([a-z0-9_]+);$} $one -> name }
            fault $page $line "the header has another $name"
        }
        return
    }
    if {![regexp {\mint main\(} $text]} {
        # A function at its begin, such as a callback, stands on its own.
        set before ""
        while {[regexp {^\s*static [^;\{]*\)\s*\{\n.*?\n\}\n} $text one]} {
            append before $one
            set text [string range $text [string length $one] end]
        }
        set text "$::given$before\nint listing(void) \{\n$text\nreturn 0;\n\}\n"
    }
    if {[string match "*#include <charttable.h>*" $text] && ![info exists ::env(CHARTTABLE_INCLUDE)]} {
        puts "$page:$line: not compiled, as CHARTTABLE_INCLUDE names no folder with charttable.h"
        return
    }
    lappend ::listings [list $page $line $text]
}
proc compile_listings {} {
    if {![llength $::listings]} return
    file mkdir $::work
    set script "cd '$::root'\n"; set n 0
    set more [expr {[info exists ::env(CHARTTABLE_INCLUDE)] ? "-I\"\$CHARTTABLE_INCLUDE\"" : ""}]
    foreach one $::listings {
        incr n
        write_file $::work/$n.c [lindex $one 2]
        append script "zig cc -std=c11 -c -o '$::work/$n.o' -Wno-everything -Werror=implicit-function-declaration -Werror=incompatible-pointer-types -Werror=int-conversion -fno-caret-diagnostics -ferror-limit=0 -Iinclude $more '$::work/$n.c' > '$::work/$n.out' 2>&1; echo \$? > '$::work/$n.code' &\n"
        if {$n % 4 == 0} { append script "wait\n" }
    }
    write_file $::work/all.sh "${script}wait\n"
    exec sh $::work/all.sh
    set n 0
    foreach one $::listings {
        incr n
        lassign $one page line text
        if {[string trim [read_file $::work/$n.code]] eq "0"} continue
        set real 0; set strange 0
        foreach row [split [read_file $::work/$n.out] \n] {
            if {![regexp {error: (.*)$} $row -> what]} continue
            # A name of the reader, such as draw() or my_buffer.
            if {[regexp {undeclared (?:identifier|function|library function) '([^']+)'} $what -> name] && ![regexp -nocase {^(tile57|charttable)} $name]} { incr strange; continue }
            incr real
            fault $page $line "the listing does not compile: $what"
        }
        if {!$real && !$strange} { fault $page $line "the listing does not compile: [string range [read_file $::work/$n.out] 0 300]" }
    }
    puts "[llength $::listings] listings compiled"
}

proc check_page {page} {
    foreach part [parts [read_file $page]] {
        lassign $part kind line text around
        check_names $page $line $text
        switch -- $kind {
            sh - bash - console { check_shell $page $kind $line $text }
            c { check_c $page $line $text }
        }
    }
}

# ---- a walk ----

# A line of a page as a pattern: a number can be any, and "..." the rest.
proc line_like {line} {
    regsub -all {[][{}()*+?\\^$|]} [string trim $line] {\\&} like
    regsub -all {\.\.\.} $like \u0001 like
    regsub -all {\.} $like {\\.} like
    regsub -all -- {-?\d+(?:\\\.\d+)?} $like {-?\d+(?:\.\d+)?} like
    regsub -all {\s+} $like {\s+} like
    return [string map [list \u0001 ".*"] $like]
}
proc walk {page} {
    set steps [parts [read_file $page]]
    file mkdir $::work/here $::work/tile57/bin
    foreach {from to} {include include zig-out/lib lib} { file link -symbolic $::work/tile57/$to $::root/$from }
    file link -symbolic $::work/tile57/bin/tile57 $::root/zig-out/bin/tile57
    set runs 0; set all [clock milliseconds]
    foreach part $steps {
        lassign $part kind line text around
        lassign $around what path
        switch -- $what {
            have { file copy $::root/$path $::work/here }
            file { write_file $::work/here/$path $text }
            run {
                incr runs
                set script "cd '$::work/here'\nTILE57='$::work/tile57'; PATH=\"\$TILE57/bin:\$PATH\"\nset -e\n"
                foreach {- one} [commands $kind $line $text] { append script $one \n }
                write_file $::work/run.sh $script
                set start [clock milliseconds]
                set bad [catch {exec sh $::work/run.sh > $::work/out 2>@1}]
                set out [read_file $::work/out]
                puts "$page:$line: [expr {[clock milliseconds] - $start}] ms: [lindex [commands $kind $line $text] 1]"
                if {$bad} { fault $page $line "a command fails: [string range [string trim $out] end-600 end]"; break }
                if {$kind ne "console"} continue
                set rows [split $out \n]; set at 0; incr line -1
                foreach want [split [string trimright $text] \n] {
                    incr line
                    if {[string trim $want] in {"" ...} || [string match {$ *} $want]} continue
                    set i $at
                    while {$i < [llength $rows] && ![regexp -- "^\\s*[line_like $want]\\s*\$" [lindex $rows $i]]} { incr i }
                    if {$i == [llength $rows]} { fault $page $line "the run does not print, or not in this order: $want" } else { set at [expr {$i + 1}] }
                }
            }
        }
    }
    puts "$page: $runs runs in [expr {[clock milliseconds] - $all}] ms, $::faults faults"
}

try {
    if {[lindex $argv 0] eq "-run"} {
        walk [lindex $argv 1]
    } else {
        set pages $argv
        if {![llength $pages]} { foreach f [dict keys $files] { if {[string match docs/docs/*.md $f] || $f eq "README.md"} { lappend pages $f } } }
        foreach page $pages { check_page $page }
        compile_listings
        puts "[llength $pages] pages, $faults faults"
    }
} finally {
    file delete -force $work
}
if {$faults} { error "a page and the source do not agree" "" }
