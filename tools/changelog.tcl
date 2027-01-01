# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# The changelog of tile57. Each change that a user can see writes its entry
# as a file in changes/ (changes/README.md), so two branches never change
# the same file.
#
#   tclsh tools/changelog.tcl                    print the entries
#   tclsh tools/changelog.tcl --merge            put the entries into the
#                                                section Unreleased (the docs)
#   tclsh tools/changelog.tcl --release VERSION DATE
#                                                make the section vVERSION
#                                                (DATE), and move the files of
#                                                changes/ to changes/VERSION/
#   tclsh tools/changelog.tcl --notes VERSION    print the text of a release: the
#                                                part of the section vVERSION
#                                                above its first area, or all of
#                                                it when nothing stands there
#   tclsh tools/changelog.tcl --check BASE       exit 1 when HEAD changes the
#                                                code since BASE and has no
#                                                entry

namespace eval changelog {
    variable root [file dirname [file dirname [file normalize [info script]]]]
    # The areas, in the order of the page.
    variable areas {Safety Rules Charts Pictures App API Speed Fixes Docs}
    variable titles {
        Safety   "Dangers and depths"
        Rules    "Symbols and rules"
        Charts   "Chart files"
        Pictures "Maps, pictures, and PDF"
        App      "The symbology app"
        API      "Programs that use tile57"
        Speed    "Speed and memory"
        Fixes    "Other fixes"
        Docs     "The website"
    }
    # The code that a user can see the effect of.
    variable code {src/* bindings/* include/* shaders/* tools/symbology/*}
    variable quiet {*_test.zig */test/* */tests/* */testdata/* *.md}
}

proc changelog::read {path} {
    set f [open $path rb]; fconfigure $f -encoding utf-8
    set d [::read $f]; close $f
    return $d
}
proc changelog::write {path text} {
    set f [open $path wb]; fconfigure $f -encoding utf-8
    puts -nonewline $f $text; close $f
}

# {area text path} of each entry, in the order of the file names.
proc changelog::entries {dir} {
    variable areas
    set out {}
    foreach p [lsort -dictionary [glob -nocomplain -directory $dir *.md]] {
        if {[file tail $p] eq "README.md"} continue
        set text [string trim [read $p]]
        if {![regexp {^<!-- area: (\w+) -->\s*(- .*)$} $text -> area text] || $area ni $areas} {
            error "[file tail $p]: the first line must be <!-- area: NAME -->, NAME one of [join $areas {, }], and then a list item"
        }
        lappend out [list $area [string trimright $text] $p]
    }
    return $out
}

# The two parts of the changelog around the section with the heading HEAD,
# and the body of the section: {before body after}.
proc changelog::section {text head} {
    set i [string first "\n## $head" $text]
    if {$i < 0} {error "CHANGELOG.md has no section $head"}
    set b [expr {[string first \n $text $i+1] + 1}]
    set e [string first "\n## " $text $b-1]
    if {$e < 0} {set e [string length $text]}
    list [string range $text 0 $b-1] [string range $text $b $e-1] [string range $text $e end]
}

# BODY with each entry at the end of the list of its area. A new area comes
# at its place in the order.
proc changelog::fold {body entries} {
    variable areas
    variable titles
    set lead ""; set parts [dict create]; set now ""
    foreach line [split [string trim $body] \n] {
        if {[regexp {^### (.*)$} $line -> now]} {dict set parts $now ""; continue}
        if {$now eq ""} {append lead $line\n} else {dict append parts $now $line\n}
    }
    foreach e $entries {
        set t [dict get $titles [lindex $e 0]]
        set old [expr {[dict exists $parts $t] ? [string trim [dict get $parts $t]] : ""}]
        dict set parts $t [string trim "$old\n[lindex $e 1]"]
    }
    set out ""
    if {[string trim $lead] ne ""} {append out [string trim $lead]\n\n}
    foreach a $areas {
        set t [dict get $titles $a]
        if {[dict exists $parts $t]} {
            append out "### $t\n\n[string trim [dict get $parts $t]]\n\n"
            dict unset parts $t
        }
    }
    dict for {t text} $parts {append out "### $t\n\n[string trim $text]\n\n"}
    return "\n[string trimright $out]\n"
}

proc changelog::merge {text entries} {
    lassign [section $text Unreleased] before body after
    return $before[fold $body $entries]$after
}

# The text above the first area of the section BODY, which is for a reader of
# the release, or all of BODY when it has none.
proc changelog::lead {body} {
    set lead [string trim [lindex [split [string map [list "\n### " \x00] \n$body] \x00] 0]]
    expr {$lead eq "" ? [string trim $body] : $lead}
}

# The changed files FILES need an entry: 1 when one is code, and none is a
# file of changes/.
proc changelog::needs {files} {
    variable code
    variable quiet
    set hit 0
    foreach f $files {
        if {[string match changes/*.md $f] && $f ne "changes/README.md"} {return 0}
        foreach q $quiet {if {[string match $q $f]} {set f ""}}
        foreach g $code {if {$f ne "" && [string match $g $f]} {set hit 1}}
    }
    return $hit
}

proc changelog::main {argv} {
    variable root
    # The text is UTF-8, also in a shell with no language.
    fconfigure stdout -encoding utf-8
    set file [file join $root CHANGELOG.md]
    set dir [file join $root changes]
    switch -- [lindex $argv 0] {
        "" {foreach e [entries $dir] {puts [lindex $e 1]}}
        --merge {
            set e [entries $dir]
            if {[llength $e]} {write $file [merge [read $file] $e]}
            puts "changelog: [llength $e] entries in the section Unreleased"
        }
        --release {
            lassign $argv - version date
            if {![regexp {^\d+\.\d+\.\d+(-[a-z]+\.?\d+)?$} $version] || ![regexp {^\d{4}-\d\d-\d\d$} $date]} {
                error "usage: tools/changelog.tcl --release VERSION YYYY-MM-DD"
            }
            set e [entries $dir]
            set text [merge [read $file] $e]
            if {[string first "\n## v$version" $text] >= 0} {error "CHANGELOG.md has v$version already"}
            write $file [string map [list "\n## Unreleased\n" "\n## Unreleased\n\n## v$version ($date)\n"] $text]
            if {[llength $e]} {
                file mkdir [file join $dir $version]
                foreach x $e {file rename [lindex $x 2] [file join $dir $version [file tail [lindex $x 2]]]}
            }
            puts "changelog: v$version with [llength $e] entries of changes/"
        }
        --notes {puts [lead [lindex [section [read $file] v[lindex $argv 1]] 1]]}
        --check {
            set base [exec git -C $root merge-base [lindex $argv 1] HEAD]
            set files [split [exec git -C $root diff --name-only $base HEAD] \n]
            set text [exec git -C $root log --format=%B $base..HEAD]
            entries $dir
            if {![needs $files]} {puts "changelog: ok"; return}
            if {[regexp -line {^No-changelog: \S} $text]} {puts "changelog: ok (No-changelog)"; return}
            puts stderr "changelog: this change of the code has no entry. Write changes/NUMBER-WORDS.md (changes/README.md), or, when no user can see it, a line \"No-changelog: REASON\" in a commit."
            exit 1
        }
        default {error "usage: tools/changelog.tcl ?--merge | --release VERSION DATE | --notes VERSION | --check BASE?"}
    }
}

if {[info exists ::argv0] && [file tail $::argv0] eq "changelog.tcl"} {
    if {[catch {changelog::main $::argv} err]} {puts stderr "changelog: $err"; exit 1}
}
