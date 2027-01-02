# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Makes the conformance pages of the docs site from the JSON report of the
# spec tests (docs/docs/guides/spec-tests.md).
#
#   tclsh tools/spec-page.tcl make REPORT OUTDIR -commit REV -suite REV
#         -date YYYY-MM-DD ?-catalogue portrayal_catalogue.xml?
#         ?-previous results.json? ?-waiting {CHECKS FAIL}?
#   tclsh tools/spec-page.tcl page OUTDIR
#   tclsh tools/spec-page.tcl check OUTDIR
#   tclsh tools/spec-page.tcl checks OUTDIR ?ID ...?
#   tclsh tools/spec-page.tcl find ID REPORT
#
# make reads the report and writes OUTDIR/results.json, then the pages.
# REV of -commit is the commit of tile57 that ran the tests, and REV of
# -suite is the commit of the suite. -previous is the results.json of the
# run before, for the history of each check (default: the one in OUTDIR).
# The pages show six words for a result, and `page::shown` makes them from the
# result and its cause. titles.json has the title of `looks.json` for each ID.
# -waiting is for a report that leaves newer checks of the suite out: how many,
# and how many of them fail. The first page says it, for this run only.
# page writes the pages again: index.html (the summary), pictures.html, and
# checks.html, from results.json, the two files of
# scripts/conformance-pictures.tcl, and the templates of tools/conformance.
# Each number of a page comes from these files. check fails when a file has
# a key or a text that is not public, or when a page is not the output of
# page. checks writes the page of each check (tools/spec-check-pages.tcl).
# find prints the case of the private suite that has the public ID.
#
# The texts that a person writes are in tools/conformance/:
#   rules.txt    each clause: its subject, its name, and what it asks
#   notes.json   why a check fails: "SUITE | CLAUSE | TITLE" with the title
#                of the page ("TITLE, case 2 of 9" for a row), and the
#                reason. The repository is public, so a key with the input
#                values of a row stops the tool
#   looks.json   what a check looks for, in words (the format is at the top
#                of tools/spec-check-pages.tcl)
#   causes.txt   the failures that matter for safety, and the decisions
#   apart.txt    the tests of the IHO that the suite does not run
#   *.html       the templates, with {{NAME}} for each part that is made
#
# results.json, format 2. An index counts from 0.
#   format    2
#   runs      the runs, the oldest first. The last one is on the page.
#             date, tile57 {version commit}, suite {commit},
#             catalogue {version commit}, totals (a count for each result,
#             and partly), and waiting {checks fail} for newer checks that
#             the run leaves out
#   subjects  id name about
#   specs     id name about
#   rules     id spec part clause subject name asks
#   causes    id kind title text safety picture risk: why a check fails.
#             kind is fault (of tile57), setup (the test program), open (not
#             decided), or purpose (a decision, also with asks and clause).
#             safety is the place in the list of the first page, or 0.
#   checks    id rule title result
#             rule is an index of rules. result is pass, fail, purpose
#             (different on purpose), untested, or apart (a test of
#             the IHO that the suite does not run, most of them for a part
#             of an ECDIS).
#             cause     index of causes, for fail and purpose
#             why       data, unwritten, level, or other, for untested
#             level     data or pixels. With no key: the drawing
#                       instructions
#             row rows  the place of a check in a table of values
#             partly    1: the test program did not check each value
#             history   [[RUN, RESULT], ...], RUN an index of runs: the
#                       first run of the check and each change after it.
#                       With no key: the same result since the first run
# The ID of a check is a hash of its name in the suite, so it stays the
# same from run to run.
#
# The spec suite is private, so the pages show results only. The tool makes
# new objects from the fields above. A field that is not in the list, also
# one that a later report adds, is not in the output. A table case has the
# input values of its row at the end of the title, as "(key=value, ...)".
# The tool removes them and numbers the rows. A name of a chart file, a
# path, a script name, or a position in a text stops the tool (exit 1).

source -encoding utf-8 [file join [file dirname [file normalize [info script]]] site-header.tcl]

namespace eval page {
    variable home [file dirname [file normalize [info script]]]
    variable root [file dirname $home]
    variable results {pass fail purpose untested apart}
    variable keys {
        top {format runs subjects specs rules causes checks}
        run {date tile57 suite catalogue totals waiting}
        rule {id spec part clause subject name asks}
        cause {id kind title text safety picture risk asks clause}
        check {id rule title result cause why level row rows partly history}
    }
    # The texts that a public string never has.
    variable private {
        {\.(tcl|000|json|zip|zig|png)\M}               "a file name"
        {(^|[\s"'(])[~.]*/[A-Za-z]|\m(cells|lib|s64|s101pc|preslib|reference)/|ENC_ROOT|[A-Za-z]:\\} "a path"
        {\m[A-Z][A-Z0-9][1-6][A-Z0-9]{5}\M(?!\d)}      "a chart name"
        {-?\d+\.\d{4,}}                                "a position"
        {\d\s*[°º]|\m\d+(\.\d+)?\s*[NSEW]\M}           "a position"
        {\m\w+=\S}                                     "an input value"
        {[{}$\[\]]}                                    "code"
    }
    variable specs {
        S-52 "Presentation Library of an ECDIS" "The look of the chart: symbols, colors, order, and the settings of the mariner."
        S-57 "Data of electronic charts" "The meaning of the chart data."
        S-58 "Checks of chart files" "The faults that a chart file can have, and charts that have them."
        S-101 "New product specification of electronic charts" "The rules that draw each object. tile57 draws with these rules."
        S-64 "Test data sets of the IHO" "The official test charts and tests of an ECDIS."
        S-164 "Test data sets of the IHO for S-101" "The official test charts and tests for charts of the new specification: edition 2.0.0, with the data of June 2026."
    }
    variable subjects {
        dangers "Rocks, wrecks, and other dangers" "Does it show the rock?"
        depths "Depths and the safety contour" "Is this water deep enough?"
        lights "Lights" "Colors, sectors, and rhythms."
        buoys "Buoys, beacons, and topmarks" "Which side is safe?"
        bridges "Bridges, cables, and pipelines" "Does the mast fit under it?"
        routes "Traffic lanes and routes" "Where do the ships go?"
        areas "Restricted and special areas" "Anchorages, limits, and rules."
        coast "Coast, harbors, and landmarks" "Land, piers, and what one sees from the sea."
        seabed "Seabed, currents, and offshore objects" "The bottom, wind farms, and platforms."
        text "Names and notes" "Texts on the chart and notes of objects."
        dates "Dates and seasons" "Objects that are there only for a time."
        display "Display settings" "Colors, order, categories, and scales."
        data "Reading of the chart data" "Values, positions, and unknown objects."
        updates "Loading and updates" "New charts and their corrections."
    }
    variable words {
        pass {Passed &#10003;} fail {Failed &#10007;} open {"Failed, not decided yet" &#10007;} error {"Test error" !}
        purpose {"Different on purpose" &#8800;} untested {"Not tested" &#8211;} apart {"Outside this suite" &#9675;}
    }
    # What the pages show for a check. `fail` is two more words here: `error`
    # when our test is wrong, and `open` when nobody has
    # decided yet which of them is wrong.
    variable kinds {pass fail open error purpose untested apart}
}

# ---- JSON: an object is a dict, an array is a list -----------------------

proc page::parse {text} {
    set i 0
    set v [Value $text i]
    Space $text i
    if {$i != [string length $text]} {error "JSON: text after the end"}
    return $v
}
proc page::Space {text iv} {
    upvar 1 $iv i
    regexp -start $i -indices {\A[ \t\r\n]*} $text m
    set i [expr {[lindex $m 1] + 1}]
}
proc page::Value {text iv} {
    upvar 1 $iv i
    Space $text i
    set c [string index $text $i]
    if {$c eq "\""} {return [Str $text i]}
    if {$c in {"\{" "\["}} {
        set end [expr {$c eq "\{" ? "\}" : "\]"}]
        set out {}
        incr i
        Space $text i
        if {[string index $text $i] eq $end} {incr i; return $out}
        while 1 {
            if {$c eq "\{"} {
                Space $text i
                set k [Str $text i]
                Space $text i
                if {[string index $text $i] ne ":"} {error "JSON: no colon at $i"}
                incr i
                dict set out $k [Value $text i]
            } else {
                lappend out [Value $text i]
            }
            Space $text i
            set d [string index $text $i]
            incr i
            if {$d eq $end} {return $out}
            if {$d ne ","} {error "JSON: no comma at $i"}
        }
    }
    if {![regexp -start $i {\A(?:true|false|null|-?[0-9][0-9.eE+-]*)} $text m]} {error "JSON: a bad value at $i"}
    incr i [string length $m]
    return [expr {$m eq "null" ? "" : $m}]
}
proc page::Str {text iv} {
    upvar 1 $iv i
    if {![regexp -start $i {\A"((?:[^"\\]|\\.)*)"} $text m s]} {error "JSON: no string at $i"}
    incr i [string length $m]
    set out ""
    while {[regexp {^([^\\]*)\\(u[0-9a-fA-F]{4}|.)(.*)$} $s -> a e s]} {
        append out $a [expr {[string length $e] == 5
            ? [format %c [scan $e u%x]]
            : [string map [list n \n t \t r \r b \b f \f] $e]}]
    }
    return $out$s
}
proc page::quote {s} {
    set out ""
    foreach c [split $s ""] {
        scan $c %c n
        append out [expr {$c in {"\"" "\\"} ? "\\$c" : $n < 32 ? [format {\u%04x} $n] : $c}]
    }
    return "\"$out\""
}

proc page::read {file} {
    set ch [open $file]
    fconfigure $ch -encoding utf-8
    set text [::read $ch]
    close $ch
    return $text
}
proc page::write {file text} {
    set ch [open $file w]
    fconfigure $ch -encoding utf-8 -translation lf
    puts $ch $text
    close $ch
}


# ---- The filter ----------------------------------------------------------

# Stops with an error when the text TEXT has something that is not public.
proc page::clean {text} {
    variable private
    foreach {re what} $private {
        if {[regexp $re $text]} {error "$what in the text \"$text\""}
    }
    return $text
}

# The title with no input values of a table row, and 1 for a table row.
proc page::title {t} {
    if {[regexp {^(.*?) \(\w+=.*\)$} $t -> base]} {return [list $base 1]}
    return [list $t 0]
}

# Why a case did not run, from its status and its message: `data` (its test
# data is not on the computer), `unwritten` (the case is a placeholder),
# `level` (the adapter cannot answer its level), or `other`.
proc page::reason {status message} {
    switch -glob -- $status:$message {
        skip:placeholder:* {return unwritten}
        "skip:needs *" {return data}
        "na:the adapter does not answer *" {return level}
    }
    return other
}

# ---- The texts of tools/conformance --------------------------------------

proc page::lines {name} {
    variable home
    set out {}
    foreach l [split [read [file join $home conformance $name]] \n] {
        if {[string trim $l] ne "" && ![string match #* $l]} {lappend out $l}
    }
    return $out
}
proc page::cells {line} {return [lmap c [split $line |] {string trim $c}]}

# rules.txt as a list of parts: spec, part, forms, and the dict of clauses.
proc page::loadRules {} {
    set out {}
    foreach l [lines rules.txt] {
        if {[string match ==* $l]} {
            set forms [lassign [cells [string range $l 2 end]] spec part]
            lappend out [list $spec $part $forms {}]
        } else {
            lassign [cells $l] clause subject name asks
            set last [lindex $out end]
            set d [lindex $last 3]
            dict set d $clause [list $subject $name $asks]
            lset out end [lreplace $last 3 3 $d]
        }
    }
    return $out
}

# The rule of a clause of the suite, as spec part clause subject name asks.
# A clause with no line gets the texts of its longest prefix.
proc page::rule {parts suite clause} {
    variable missing
    set spec [expr {$suite eq "S-101PC" ? "S-101" : $suite}]
    set best {}
    foreach p $parts {
        lassign $p s part forms d
        if {$s ne $spec || ($spec eq "S-101" && ($suite eq "S-101PC") != ($part eq "Portrayal Catalogue"))} continue
        foreach form [concat $forms {{}}] {
            if {$form ne "" && ![string match $form* $clause]} continue
            set c [string trim [string range $clause [string length $form] end]]
            for {set n [string length $c]} {$n > 0} {incr n -1} {
                set k [string range $c 0 $n-1]
                if {![dict exists $d $k] || [regexp {[0-9]$} $k] && [string is digit -strict [string index $c $n]]} continue
                # An exact clause first, then a named part, then the length.
                set score [expr {($n == [string length $c]) * 1000 + ($form ne "") * 100 + $n}]
                if {$best eq "" || $score > [lindex $best 0]} {set best [list $score $s $part $c {*}[dict get $d $k]]}
                break
            }
            if {$form ne ""} break
        }
    }
    if {$best eq ""} {
        lappend missing "$suite $clause"
        return [list $spec "" $clause data "Clause $clause" "The text of this rule is not written yet."]
    }
    if {[lindex $best 0] < 1000} {lappend missing "$suite $clause (it has the text of a shorter clause)"}
    return [lrange $best 1 end]
}

# The causes: a dict with the text of the note as the key.
proc page::loadCauses {dir} {
    set safety {}
    set out {}
    foreach l [lines causes.txt] {
        lassign [cells $l] first b c d e f
        lassign $first kind id
        if {$kind eq "safety"} {
            dict set safety $id [list [expr {[dict size $safety] + 1}] $b]
        } else {
            dict set out "On purpose: $id" [dict create id $id kind purpose title $c text $e risk $f safety 0 picture 0 asks $d clause $b]
        }
    }
    set f [parse [read [file join $dir failures.json]]]
    foreach g [dict get $f groups] {foreach c [dict get $g causes] {Cause out $safety $c 1}}
    foreach c [dict get $f bare] {Cause out $safety $c 0}
    foreach c [dict get $f other] {Cause out $safety $c 0}
    return $out
}
proc page::Cause {outv safety c picture} {
    upvar 1 $outv out
    set id [dict get $c id]
    lassign {0 ""} n risk
    if {[dict exists $safety $id]} {lassign [dict get $safety $id] n risk}
    if {[dict exists $c risk]} {set risk [dict get $c risk]}
    set texts [dict get $c reasons]
    if {![llength $texts]} {set texts [list "No check: $id"]}
    foreach t $texts {
        dict set out $t [dict create id $id kind [kind $t] title [dict get $c title] text [sentence $t] risk $risk safety $n picture $picture]
    }
}
proc page::kind {note} {
    switch -glob -- $note {
        "Fault of tile57:*" - "No check:*" {return fault}
        "Test setup*" {return setup}
        "On purpose:*" {return purpose}
    }
    return open
}
proc page::sentence {note} {
    if {[string match "No check:*" $note]} {return ""}
    regsub {^(Fault of tile57|Open decision|Test setup, not the chart|Not known yet if the fault is in tile57 or in the test setup): } $note {} t
    return [string toupper $t 0 0]
}

# ---- make ----------------------------------------------------------------

proc page::Get {d k {default ""}} {return [expr {[dict exists $d $k] ? [dict get $d $k] : $default}]}
proc page::hash {r} {
    set id [Get $r id]
    if {$id eq ""} {set id "[dict get $r suite]|[dict get $r clause]|[dict get $r title]"}
    return [format %08x [zlib crc32 [encoding convertto utf-8 $id]]]
}
proc page::slug {s} {return [string trim [regsub -all {[^a-z0-9.]+} [string tolower $s] -] -]}
proc page::obj {args} {
    set out {}
    foreach {k v} $args {lappend out "[quote $k]: $v"}
    return "{[join $out {, }]}"
}
proc page::arr {rows} {return "\[\n[join $rows ,\n]\n\]"}

# The notes. TITLES has the public title of each check of the report.
proc page::notes {titles} {
    variable home
    variable stale {}
    set out {}
    dict for {k v} [parse [read [file join $home conformance notes.json]]] {
        clean $k
        clean $v
        if {![dict exists $titles $k]} {lappend stale $k}
        dict set out $k $v
    }
    return $out
}

proc page::make {report dir args} {
    variable subjects
    variable specs
    variable missing {}
    set o [dict create -commit "" -suite "" -date "" -catalogue "" -previous [file join $dir results.json] -waiting ""]
    foreach {k v} $args {
        if {![dict exists $o $k]} {error "a bad option: $k"}
        dict set o $k $v
    }
    if {![regexp {^\d{4}-\d\d-\d\d$} [dict get $o -date]]} {error "-date needs YYYY-MM-DD"}
    if {[dict get $o -commit] eq ""} {error "-commit needs the commit that ran the tests"}
    if {![regexp {^[0-9a-f]{7,40}$} [dict get $o -suite]]} {error "-suite needs the commit of the suite"}
    variable root
    set sha [exec git -C $root rev-parse --verify [dict get $o -commit]^{commit}]
    set tag [exec git -C $root describe --tags --always $sha]
    set pc [lindex [exec git -C $root ls-tree $sha vendor/S-101_Portrayal-Catalogue] 2]
    set version ""
    if {[dict get $o -catalogue] ne ""} {
        regexp {<pc:portrayalCatalog[^>]*\sversion="([^"]*)"} [read [dict get $o -catalogue]] -> version
    }
    set run [dict create date [dict get $o -date] tile57 [dict create version $tag commit $sha] \
        suite [dict create commit [dict get $o -suite]] catalogue [dict create version $version commit $pc]]
    if {[dict get $o -waiting] ne ""} {
        lassign [dict get $o -waiting] n k
        if {![string is digit -strict $n] || ![string is digit -strict $k] || $k > $n} {error "-waiting needs {CHECKS FAIL}"}
        dict set run waiting [dict create checks $n fail $k]
    }

    # The runs before this one, and the history of each check.
    set runs {}
    set old {}
    if {[file exists [dict get $o -previous]]} {
        set p [parse [read [dict get $o -previous]]]
        if {[dict get $p format] == 2} {
            set runs [dict get $p runs]
            foreach c [dict get $p checks] {
                dict set old [dict get $c id] [Get $c history [list [list 0 [dict get $c result]]]]
            }
            # The same run again takes the place of its first form.
            if {[dict remove [lindex $runs end] totals] eq $run} {
                set runs [lrange $runs 0 end-1]
                set n [llength $runs]
                dict for {k h} $old {dict set old $k [lmap e $h {if {[lindex $e 0] >= $n} continue; set e}]}
            }
        }
    }
    set now [llength $runs]

    # The public title of each case, and its place in its table.
    set cases [dict get [parse [read $report]] results]
    if {![llength $cases]} {error "the report has no case"}
    set total {}
    foreach r $cases {
        lassign [title [dict get $r title]] t row
        if {$row} {dict incr total [list [dict get $r suite] [dict get $r clause] $t]}
    }
    set titles {}
    set at {}
    set rows {}
    foreach r $cases {
        lassign [title [dict get $r title]] t row
        set key [list [dict get $r suite] [dict get $r clause] $t]
        set full [join $key " | "]
        set place {}
        if {$row} {
            dict incr at $key
            set place [list row [dict get $at $key] rows [dict get $total $key]]
            append full ", case [dict get $at $key] of [dict get $total $key]"
        }
        dict set titles $full 1
        lappend rows [list $r $t $place $full]
    }
    set notes [notes $titles]
    set apart {}
    foreach l [lines apart.txt] {dict set apart [join [cells $l] " | "] 1}
    set causes [loadCauses $dir]
    set parts [loadRules]

    set count {pass 0 fail 0 purpose 0 untested 0 apart 0 partly 0}
    set ruleAt {}
    set rules {}
    set seen {}
    set checks {}
    variable nocause 0
    foreach entry $rows {
        lassign $entry r t place full
        foreach s [list [dict get $r suite] [dict get $r clause] $t] {clean $s}
        set status [dict get $r status]
        if {$status ni {pass fail skip na}} {error "the status \"$status\""}
        if {[dict get $r level] ni {data portrayal pixels}} {error "the level \"[dict get $r level]\""}
        set id [hash $r]
        if {[dict exists $seen $id]} {error "two checks have the ID $id: give one of them a name of its own"}
        dict set seen $id 1
        set rule [rule $parts [dict get $r suite] [dict get $r clause]]
        set rkey [lrange $rule 0 2]
        if {![dict exists $ruleAt $rkey]} {
            dict set ruleAt $rkey [dict size $ruleAt]
            lassign $rule spec part clause subject name asks
            set part [string trim $part]
            foreach s [list $clause $name $asks] {clean $s}
            if {![dict exists [Subjects] $subject]} {error "no subject \"$subject\" for $spec $clause"}
            lappend rules [obj id [quote [slug "$spec-[string index $part 0]-$clause"]] spec [quote $spec] part [quote $part] \
                clause [quote $clause] subject [quote $subject] name [quote $name] asks [quote $asks]]
        }
        set result [dict get {pass pass fail fail skip untested na untested} $status]
        # A check of the list that runs one day keeps its result.
        if {$result eq "untested" && [dict exists $apart $full]} {set result apart}
        set extra {}
        if {$status eq "fail"} {
            if {[dict exists $notes $full]} {
                set note [dict get $notes $full]
                if {![dict exists $causes $note]} {
                    if {[kind $note] eq "purpose"} {error "no decision in causes.txt for the note \"$note\""}
                    dict set causes $note [dict create id "note-[format %08x [zlib crc32 $note]]" kind [kind $note] \
                        title [string trimright [sentence $note] .] text [sentence $note] risk "" safety 0 picture 0]
                }
                if {[dict get $causes $note kind] eq "purpose"} {set result purpose}
                lappend extra cause [lsearch -exact [dict keys $causes] $note]
            } else {incr nocause}
        } elseif {$result eq "untested"} {
            lappend extra why [quote [reason $status [Get $r message]]]
        }
        if {[dict get $r level] ne "portrayal"} {lappend extra level [quote [dict get $r level]]}
        lappend extra {*}$place
        if {$status eq "pass" && [llength [Get $r unchecked]]} {lappend extra partly 1; dict incr count partly}
        dict incr count $result
        set h [Get $old $id]
        if {[lindex $h end 1] ne $result} {lappend h [list $now $result]}
        if {[llength $h] > 1 || [lindex $h 0 0] > 0} {
            lappend extra history "\[[join [lmap e $h {string cat "\[[lindex $e 0], [quote [lindex $e 1]]\]"}] {, }]\]"
        }
        lappend checks [obj id [quote $id] rule [dict get $ruleAt $rkey] title [quote $t] result [quote $result] {*}$extra]
    }
    dict set run totals $count
    lappend runs $run
    file mkdir $dir
    write [file join $dir results.json] [obj format 2 \
        runs [arr [lmap r $runs {Run $r}]] \
        subjects [arr [lmap {i n a} $subjects {obj id [quote $i] name [quote $n] about [quote $a]}]] \
        specs [arr [lmap {i n a} $specs {obj id [quote $i] name [quote $n] about [quote $a]}]] \
        rules [arr $rules] causes [arr [lmap c [dict values $causes] {Causeobj $c}]] checks [arr $checks]]
    page $dir
    return [check $dir]
}
proc page::Subjects {} {
    variable subjects
    set d {}
    foreach {i n a} $subjects {dict set d $i [list $n $a]}
    return $d
}
proc page::Run {r} {
    dict with r {}
    set more [expr {[dict exists $r waiting] ? [list waiting [obj {*}[dict get $r waiting]]] : {}}]
    return [obj date [quote $date] tile57 [obj version [quote [dict get $tile57 version]] commit [quote [dict get $tile57 commit]]] \
        suite [obj commit [quote [dict get $suite commit]]] \
        catalogue [obj version [quote [dict get $catalogue version]] commit [quote [dict get $catalogue commit]]] totals [obj {*}$totals] {*}$more]
}
proc page::Causeobj {c} {
    set out {}
    dict for {k v} $c {
        if {$k ni {safety picture}} {clean $v; set v [quote $v]}
        lappend out $k $v
    }
    return [obj {*}$out]
}

# ---- page: the HTML ------------------------------------------------------

proc page::h {s} {return [string map {& &amp; < &lt; > &gt; \" &quot;} $s]}
proc page::num {n} {
    while {[regsub {^(\d+)(\d{3})} $n {\1,\2} n]} {}
    return $n
}
proc page::many {n one {many ""}} {return "[num $n] [expr {$n == 1 ? $one : $many eq "" ? "${one}s" : $many}]"}
proc page::day {date} {return [clock format [clock scan $date -format %Y-%m-%d -gmt 1] -format "%B %e, %Y" -gmt 1 -locale en_US]}
# A sign and a word for a result: never a color alone.
proc page::mark {result {n ""}} {
    variable words
    lassign [dict get $words $result] word sign
    if {$result eq "error" && $n ne "" && $n != 1} {append word s}
    return "<span class=\"st $result\"><span aria-hidden=\"true\">$sign</span> [expr {$n eq "" ? $word : "[num $n] [string tolower $word]"}]</span>"
}
# The word of the pages for a RESULT with its CAUSE: one of `kinds`.
proc page::Kind {result cause} {
    if {$result ne "fail"} {return $result}
    if {$cause eq ""} {return open}
    return [dict get {fault fail setup error open open} [dict get $cause kind]]
}
proc page::shown {c causes} {
    return [Kind [dict get $c result] [expr {[dict exists $c cause] ? [lindex $causes [dict get $c cause]] : ""}]]
}
proc page::bar {count} {
    variable kinds
    set out ""
    # What the suite does not run is no part of the bar.
    foreach r $kinds {
        if {$r ne "apart" && [Get $count $r 0]} {append out "<i class=\"$r\" style=\"flex-grow:[dict get $count $r]\"></i>"}
    }
    return "<span class=\"bar\" aria-hidden=\"true\">$out</span>"
}
proc page::query {args} {
    return "checks.html?[join [lmap {k v} $args {string cat $k = [string map {{ } + & %26 / %2F} $v]}] {&amp;}]"
}
# The counts with a link to the list for each one that is not 0.
proc page::counts {count args} {
    variable kinds
    set out {}
    foreach r $kinds {
        if {[Get $count $r 0]} {lappend out "<a href=\"[query {*}$args result $r]\">[mark $r [dict get $count $r]]</a>"}
    }
    if {![llength $out]} {return [mark untested]}
    return [join $out " "]
}
proc page::zero {} {return {pass 0 fail 0 open 0 error 0 purpose 0 untested 0 apart 0}}

proc page::page {dir} {
    foreach {name text} [pages $dir] {write [file join $dir $name] $text}
    return "spec-page: [file join $dir index.html]"
}

# The three pages, as NAME TEXT ...
proc page::pages {dir} {
    variable home
    variable subjects
    variable specs
    set d [parse [read [file join $dir results.json]]]
    set fails [parse [read [file join $dir failures.json]]]
    # The causes with a fix on the main branch.
    set done {}
    foreach g [dict get $fails groups] {foreach c [dict get $g causes] {if {[dict exists $c done]} {lappend done [dict get $c id]}}}
    set good [parse [read [file join $dir successes.json]]]
    set run [lindex [dict get $d runs] end]
    set t [zero]
    set rules [dict get $d rules]
    set causes [dict get $d causes]

    set bySubject {}; set bySpec {}; set byRule {}; set byCause {}
    set clauses {}
    set pixels 0
    set blind 0
    set nocause 0
    foreach c [dict get $d checks] {
        set r [lindex $rules [dict get $c rule]]
        set res [shown $c $causes]
        dict incr t $res
        foreach {v k} [list bySubject [dict get $r subject] bySpec [dict get $r spec] byRule [dict get $c rule]] {
            if {![dict exists [set $v] $k]} {dict set $v $k [zero]}
            dict set $v $k $res [expr {[dict get [set $v] $k $res] + 1}]
        }
        if {[Get $c level] eq "pixels" && $res ne "apart"} {incr pixels; incr blind [expr {$res eq "untested"}]}
        if {[dict exists $c cause]} {
            dict incr byCause [dict get [lindex $causes [dict get $c cause]] id]
        } elseif {$res eq "open"} {incr nocause}
    }
    set all [expr {[tcl::mathop::+ {*}[dict values $t]] - [dict get $t apart]}]
    set failed [expr {[dict get $t fail] + [dict get $t open]}]
    set ran [expr {$all - [dict get $t untested]}]

    # ---- the summary
    set p [dict create]
    set sha [dict get $run tile57 commit]
    # The lead names the checks that do not pass, and the decision beside
    # them: who runs the suite sees them as failed.
    set differ [dict get $t purpose]
    set lead "<b>[num [dict get $t pass]] of [num $all]</b> checks passed"
    append lead [expr {$failed + $differ ? ", and [num [expr {$failed + $differ}]] did not pass." : ". None failed."}]
    if {$failed && $differ} {append lead " [num $failed] of them failed[expr {[dict get $t open] ? ", and for [num [dict get $t open]] of these it is not decided yet if tile57 or our test is wrong" : ""}]."} elseif {[dict get $t open]} {append lead " For [num [dict get $t open]] of them it is not decided yet if tile57 or our test is wrong."}
    if {$differ} {
        append lead " In [expr {$failed ? "the other [num $differ]" : "[expr {$differ == 1 ? "this one" : "these [num $differ]"}]"}], tile57 is <a href=\"#purpose\">different from the rule on purpose</a>:"
        foreach c $causes {
            if {[dict get $c kind] ne "purpose" || ![Get $byCause [dict get $c id] 0]} continue
            append lead " <b>[h [dict get $c title]].</b> [string trimright [h [dict get $c risk]] .]."
        }
    }
    if {[dict get $t error]} {append lead " [many [dict get $t error] {has an error} {have an error}] in the test itself."}
    if {[dict get $t untested]} {append lead " [num [dict get $t untested]] did not run."}
    dict set p lead $lead
    set k [Get $t apart 0]
    dict set p apart [expr {$k ? "<p>The whole report has [num [expr {$all + $k}]] checks. The other [num $k] are tests of the IHO that this suite does not run. Most of them are for the full display system of a ship, such as its routes, its radar, and the buttons of its screen. <a href=\"[query result apart]\">They stand apart</a> and are not in the count.</p>" : ""}]
    set w [Get $run waiting]
    dict set p waiting [expr {$w eq "" ? "" : "<p><b>[many [dict get $w checks] {newer check is} {newer checks are}] not on these pages yet, and [num [dict get $w fail]] of them [expr {[dict get $w fail] == 1 ? "fails" : "fail"}].</b></p>"}]
    dict set p run "Run of [day [dict get $run date]] with tile57 commit <a href=\"https://github.com/beetlebugorg/tile57/commit/$sha\"><code>[string range $sha 0 9]</code></a> and the test suite at commit <code>[string range [dict get $run suite commit] 0 9]</code>."
    dict set p totalbar [bar $t]
    dict set p totals [counts $t]
    set list {}
    foreach c [lsort -integer -index 1 [lmap c $causes {list $c [dict get $c safety]}]] {
        lassign $c c n
        if {!$n} continue
        set id [dict get $c id]
        set k [Get $byCause $id 0]
        if {$id in $done} continue
        # A cause of a check that passes now is not on the list.
        if {!$k && [dict get $c text] ne ""} continue
        set href [expr {[dict get $c picture] ? "pictures.html#$id" : [query cause $id]}]
        set word [expr {$k ? "[many $k check]" : "Found by hand, with no check yet"}]
        lappend list "<li><a href=\"$href\"><b>[h [dict get $c title]]</b></a> <span>[h [dict get $c risk]]</span> <small>[mark fail] $word</small></li>"
    }
    dict set p safety [expr {[llength $list] ? "<ul class=\"safety\">\n[join $list \n]\n</ul>" : ""}]
    dict set p safetycount [llength $list]
    set text "Of the [many $failed {check that failed} {checks that failed}], [num [dict get $t fail]] show a fault of tile57, and [num [dict get $t open]] are not decided yet."
    if {$nocause} {append text " For [num $nocause], the cause is not written yet."}
    append text " <a href=\"checks.html?result=fail\">Show each fault</a> \u00b7 <a href=\"checks.html?result=open\">Show what is not decided</a>"
    if {!$failed} {set text "[expr {$differ ? "Each check that ran passed, except [expr {$differ == 1 ? "one that is" : "[num $differ] that are"}] <a href=\"#purpose\">different on purpose</a>." : "No check of this run failed."}] That does not prove that tile57 has no fault, because a check finds only what it asks for."}
    dict set p causes $text
    set list {}
    foreach {id name about} $subjects {
        set c [Get $bySubject $id [zero]]
        lappend list "<li><h3><a href=\"[query subject $id]\">[h $name]</a></h3><p>[h $about]</p>[bar $c]<div class=\"counts\">[counts $c subject $id]</div></li>"
    }
    dict set p subjects [join $list \n]
    set list {}
    foreach {id name about} $specs {
        set c [Get $bySpec $id [zero]]
        set n [llength [lmap r $rules {if {[dict get $r spec] ne $id} continue; set r}]]
        set v ""
        if {$id eq "S-101" && [dict get $run catalogue version] ne ""} {set v " Version [h [dict get $run catalogue version]] of its Portrayal Catalogue."}
        lappend list "<li><h3><a href=\"[query spec $id]\">$id</a></h3><p>[h $name]. [h $about]$v [many $n {clause has} {clauses have}] checks.</p>[bar $c]<div class=\"counts\">[counts $c spec $id]</div></li>"
    }
    dict set p specs [join $list \n]
    set list {}
    foreach c $causes {
        if {[dict get $c kind] ne "purpose"} continue
        set id [dict get $c id]
        set k [Get $byCause $id 0]
        set more [expr {$k ? "<a href=\"[query cause $id]\">[many $k check]</a> of this run." : "No check of this run has this difference."}]
        lappend list "<li id=\"purpose-$id\"><h3>[mark purpose] [h [dict get $c title]]</h3><dl><dt>The rule ([h [dict get $c clause]])</dt><dd>[h [dict get $c asks]]</dd><dt>tile57</dt><dd>[h [dict get $c text]]</dd><dt>Why</dt><dd>[h [dict get $c risk]]</dd><dt>Checks</dt><dd>$more</dd></dl></li>"
    }
    dict set p purpose [join $list \n]
    dict set p pixels [expr {$pixels ? "[many $pixels {check looks} {checks look}] at the finished picture[expr {$blind ? ", and [num $blind] of them did not run" : ""}]. The others read the symbols, lines, colors, and texts that tile57 selects." : "The checks read the symbols, lines, colors, and texts that tile57 selects. No check of this run looks at the finished picture."}]
    dict set p history [History $d $t]

    # ---- the pictures
    set goodnav {}; set goodlist {}; set cards {}
    foreach g [dict get $good pictures] {
        set id [dict get $g id]
        set sum [zero]
        set rows {}
        foreach r [dict get $g rules] {
            regexp {^(\S+) (.*)$} $r -> spec clause
            set i 0
            foreach x $rules {
                if {[dict get $x spec] eq $spec && ([dict get $x clause] eq $clause || $spec eq "S-64" && [string match $clause* [dict get $x clause]])} {
                    set c [dict get $byRule $i]
                    lappend rows "<li><a href=\"[query rule [dict get $x id]]\">[h "$spec [dict get $x part], [dict get $x clause]"]</a>: [num [dict get $c pass]] of [many [tcl::mathop::+ {*}[dict values $c]] {check passes} {checks pass}]</li>"
                    set rows [lsort -unique $rows]
                }
                incr i
            }
        }
        if {![llength $rows]} {set rows [list "<li>[h [join [dict get $g rules] {, }]]: no check of this rule ran</li>"]}
        set title [h [dict get $g title]]
        lappend goodnav "<li><a href=\"#$id\">$title</a></li>"
        set figs {}
        foreach s [dict get $g shots] {lappend figs [Figure pass [dict get $s caption] [dict get $s src] [dict get $s alt] [dict get $g size] [dict get $g rings]]}
        lappend goodlist "<article class=\"shot\" id=\"$id\"><h3>$title</h3><p><b>What the rule asks.</b> [h [dict get $g asks]]</p><p><b>What tile57 draws.</b> [h [dict get $g draws]]</p><div class=\"pair\">[join $figs {}]</div><dl class=\"facts\"><dt>Setting</dt><dd>[h [dict get $g setting]]</dd><dt>Chart</dt><dd>NOAA [dict get $g cell], 1:[num [dict get $g scale]], [h [dict get $g place]]. Public domain. Not for navigation.</dd><dt>Checks of the rule</dt><dd><ul>[join $rows {}]</ul></dd></dl></article>"
        dict set cards $id [Card pass $id $title [lindex [dict get $g shots] 0] [dict get $g size]]
    }
    set failnav {}; set faillist {}; set donenav {}; set donelist {}; set pairs {}
    foreach g [dict get $fails groups] {
        set open {}
        foreach c [dict get $g causes] {
            set id [dict get $c id]
            set title [h [dict get $c title]]
            set k [Get $byCause $id 0]
            set fixed [expr {$id in $done}]
            if {$fixed && $k} {error "the cause $id is done, and [many $k {check fails} {checks fail}] for it"}
            lappend [expr {$fixed ? "donenav" : "failnav"}] "<li><a href=\"#$id\">$title</a></li>"
            set by {}
            if {$fixed} {foreach r [dict get $c done] {append by " <a href=\"https://github.com/beetlebugorg/tile57/commit/$r\"><code>$r</code></a>"}}
            set names [expr {$fixed ? {"What tile57 drew before" "What it draws now"} : {"What tile57 draws now" "What it must draw (with the fix)"}}]
            set checks [expr {$k ? "<a href=\"[query cause $id]\">[many $k {check fails} {checks fail}]</a>" : [h [dict get $c found]]}]
            dict set pairs $id [list $c "<div class=\"pair\">[Figure fail [expr {$fixed ? "Before" : "Now"}] [dict get $c before] [dict get $c alt_before] [dict get $c size] [dict get $c rings]][Figure pass [expr {$fixed ? "Now" : "With the fix"}] [dict get $c after] [dict get $c alt_after] [dict get $c size] [dict get $c rings]]</div>"]
            append [expr {$fixed ? "donelist" : "open"}] "<article class=\"shot\" id=\"$id\"><h4>$title</h4><p>[h [dict get $c risk]]</p><div class=\"pair\">[Figure fail [lindex $names 0] [dict get $c before] [dict get $c alt_before] [dict get $c size] [dict get $c rings]][Figure pass [lindex $names 1] [dict get $c after] [dict get $c alt_after] [dict get $c size] [dict get $c rings]]</div><dl class=\"facts\"><dt>Look for</dt><dd>[h [dict get $c look]]</dd><dt>Setting</dt><dd>[h [dict get $c setting]]</dd><dt>Chart</dt><dd>NOAA [dict get $c cell], 1:[num [dict get $c scale]], [h [dict get $c place]]. Public domain. Not for navigation.</dd><dt>Rule</dt><dd>[h [dict get $c rule]]</dd><dt>Fix</dt><dd>[h [dict get $c fix]]$by</dd><dt>Checks</dt><dd>$checks</dd></dl></article>\n"
            if {!$fixed} {dict set cards $id [Card fail $id $title [dict create src [dict get $c before] alt [dict get $c alt_before]] [dict get $c size]]}
        }
        if {$open ne ""} {append faillist "<h3 class=\"group\">[h [dict get $g title]]</h3>\n$open"}
    }
    foreach {key name} {bare bare other other} {
        set $name {}
        foreach c [dict get $fails $key] {
            # With no check that fails, it is repaired.
            set k [Get $byCause [dict get $c id] 0]
            if {!$k} continue
            append $name "<li id=\"[dict get $c id]\"><b>[h [dict get $c title]]</b> [h [dict get $c why]] <a href=\"[query cause [dict get $c id]]\">[many $k check]</a></li>\n"
        }
    }
    dict set p goodnav [join $goodnav {}]
    dict set p failnav [join $failnav {}]
    dict set p donenav [join $donenav {}]
    dict set p done $donelist
    dict set p donecount [llength $donenav]
    dict set p good [join $goodlist \n]
    dict set p goodcommit [dict get $good engine]
    # A part with nothing in it does not show.
    set rev [dict get $fails before]
    dict set p fail [expr {$faillist eq "" ? "<p>No picture on this page shows a fault of this run.</p>" : "<p>Each pair shows one place with the same settings. The left picture is what tile57 draws now (commit <a href=\"https://github.com/beetlebugorg/tile57/commit/$rev\"><code>$rev</code></a>). The right picture is what it must draw: a picture of the program with the fix, and not a drawing by hand. [h [dict get $fails fixed]]</p>\n$faillist"}]
    dict set p bare [expr {$bare eq "" ? "" : "<h3 class=\"group\">Faults with no picture</h3>\n<p>These causes are faults of tile57 too. A real chart cannot show them, or the picture does not change.</p>\n<ul class=\"bare\">\n$bare</ul>\n"}]
    dict set p other [expr {$other eq "" ? "" : "<h3 class=\"group\">Failures that are not faults of the chart</h3>\n<p>These checks fail because of the test program, or the cause is not decided.</p>\n<ul class=\"bare\">\n$other</ul>\n"}]
    dict set p goodcount [llength $goodnav]
    dict set p failcount [llength $failnav]
    set pick {}
    foreach id {wreck contour sectors no-sounding across bridge} {if {[dict exists $cards $id]} {append pick [dict get $cards $id] \n}}
    dict set p cards $pick
    # The page "How we test": the counts of the levels, and some pairs. The
    # levels add up to the number in its title, so `apart` is not in them.
    set level {data 0 drawing 0 pixels 0}
    foreach c [dict get $d checks] {if {[dict get $c result] ne "apart"} {dict incr level [expr {[dict exists $c level] ? [dict get $c level] : "drawing"}]}}
    dict for {k v} $level {dict set p n-$k [num $v]}
    dict set p hero [expr {[dict exists $pairs across] ? [lindex [dict get $pairs across] 1] : ""}]
    set list {}
    foreach id {bridge arcs approximate} {
        if {![dict exists $pairs $id]} continue
        lassign [dict get $pairs $id] c pair
        lappend list "<li><h3>[h [dict get $c title]]</h3><p>[h [dict get $c risk]] [h [dict get $c place]].</p>$pair</li>"
    }
    dict set p examples "<ul class=\"examples\">[join $list \n]</ul>"
    dict set p all [num $all]

    set out {}
    foreach name {index pictures checks tests} {
        set text [read [file join $home conformance $name.html]]
        set top [Top $run]
        set text [string map [list "{{top}}" $top] $text]
        set map {}
        dict for {k v} $p {lappend map "{{$k}}" $v}
        foreach n {index pictures checks tests} {lappend map "{{at-$n}}" [expr {$n eq $name ? { aria-current="page"} : ""}]}
        set text [string map $map $text]
        if {[regexp {\{\{[a-z-]+\}\}} $text m]} {error "$name.html: no part $m"}
        lappend out $name.html [string trimright $text]
    }
    # The titles that a person can read, for the list of all checks.
    set known {}
    foreach c [dict get $d checks] {dict set known [dict get $c id] 1}
    set titles {}
    dict for {id look} [loadLooks $known] {
        if {[dict exists $look says]} {lappend titles "[quote $id]: [quote [string map [list \u2297 "its symbol"] [dict get $look says]]]"}
    }
    lappend out titles.json "{[join $titles ",\n"]}"
    return $out
}
# The top of each page: the header of the site, the links of the pages, and the
# day and the commit of the run. So a reader sees when the results are older than
# a repair.
proc page::Top {run} {
    variable home
    variable root
    set end {<div class="bb-end"><button class="theme" type="button" hidden>Theme</button></div>}
    set sha [dict get $run tile57 commit]
    set checked "Checked on [day [dict get $run date]], with tile57 commit <a href=\"https://github.com/beetlebugorg/tile57/commit/$sha\"><code>[string range $sha 0 9]</code></a>. A later repair is not in these results yet."
    return [string map [list "{{checked}}" $checked "{{site-header}}" [siteHeader $root ../ $end]] [read [file join $home conformance top.html]]]
}
proc page::Figure {class caption src alt size rings} {
    lassign $size w h
    set o ""
    foreach r $rings {
        lassign $r x y d
        append o "<span class=\"ring\" style=\"left:$x%;top:$y%;width:$d%\"></span>"
    }
    set sign [expr {$class eq "pass" ? "&#10003;" : "&#10007;"}]
    return "<figure class=\"$class\"><figcaption><span aria-hidden=\"true\">$sign</span> [h $caption]</figcaption><div class=\"pic\"><a href=\"$src\"><img src=\"$src\" alt=\"[h $alt]\" width=\"$w\" height=\"$h\" loading=\"lazy\" decoding=\"async\"></a>$o</div></figure>"
}
proc page::Card {class id title shot size} {
    lassign $size w h
    return "<li class=\"$class\"><a href=\"pictures.html#$id\"><img src=\"[dict get $shot src]\" alt=\"\" width=\"$w\" height=\"$h\" loading=\"lazy\" decoding=\"async\"><span>[mark $class]<b>$title</b></span></a></li>"
}
# The earlier runs, when there are any.
# LAST has the kinds of the last run. An earlier run has only its results.
proc page::History {d last} {
    set runs [dict get $d runs]
    if {[llength $runs] < 2} {return "<p>This is the first run on this page. Each later run adds a row, and each check gets its history.</p>"}
    set out ""
    foreach r [lreverse $runs] {
        set t [expr {$out eq "" ? $last : [dict get $r totals]}]
        append out "<li><span>[day [dict get $r date]], <code>[string range [dict get $r tile57 commit] 0 9]</code></span>[bar $t]<span class=\"counts\">[join [lmap k {pass fail open error purpose untested apart} {if {![Get $t $k 0]} continue; mark $k [dict get $t $k]}] { }]</span></li>"
    }
    return "<ul class=\"runs\">$out</ul>\n<p>An earlier run counts a check as failed also when nothing is decided, or when our test is wrong.</p>"
}

# ---- check and find ------------------------------------------------------

proc page::Only {d kind} {
    variable keys
    foreach k [dict keys $d] {if {$k ni [dict get $keys $kind]} {error "the key \"$k\" in a $kind"}}
}
proc page::check {dir} {
    variable results
    variable missing
    variable stale
    variable nocause
    set d [parse [read [file join $dir results.json]]]
    Only $d top
    foreach r [dict get $d runs] {Only $r run}
    foreach r [dict get $d rules] {
        Only $r rule
        foreach k {clause name asks} {clean [dict get $r $k]}
    }
    foreach c [dict get $d causes] {
        Only $c cause
        foreach k {title text risk} {clean [dict get $c $k]}
    }
    set count {pass 0 fail 0 purpose 0 untested 0 apart 0 partly 0}
    set seen {}
    foreach c [dict get $d checks] {
        Only $c check
        clean [dict get $c title]
        if {![regexp {^[0-9a-f]{8}$} [dict get $c id]] || [dict exists $seen [dict get $c id]]} {error "the ID \"[dict get $c id]\""}
        dict set seen [dict get $c id] 1
        if {[dict get $c result] ni $results} {error "the result \"[dict get $c result]\""}
        if {[Get $c why other] ni {data unwritten level other}} {error "the reason \"[dict get $c why]\""}
        dict incr count [dict get $c result]
        dict incr count partly [Get $c partly 0]
    }
    if {$count ne [dict get [lindex [dict get $d runs] end] totals]} {error "the totals differ from the checks"}
    foreach {name text} [pages $dir] {
        if {[read [file join $dir $name]] ne "$text\n"} {error "$name is not the output of the tool: run spec-page.tcl page"}
    }
    # The words of the pages of the checks.
    variable staleLooks
    loadLooks $seen
    set out "spec-page: [llength [dict get $d checks]] checks, $count"
    if {[info exists missing] && [llength $missing]} {append out "\nrules.txt has no line for: [join [lsort -unique $missing] {, }]"}
    if {[info exists stale] && [llength $stale]} {append out "\nnotes of notes.json that are for no check of the report: [llength $stale]"}
    if {[llength $staleLooks]} {append out "\nlooks.json has words for no check of the run: [join $staleLooks {, }]"}
    if {[info exists nocause] && $nocause} {append out "\nfailed checks with no note in notes.json: $nocause"}
    return $out
}
proc page::find {id report} {
    foreach r [dict get [parse [read $report]] results] {
        if {[hash $r] eq $id} {return "[file tail [dict get $r file]] [Get $r id]\n[dict get $r suite] [dict get $r clause]: [dict get $r title]\n[dict get $r status] [Get $r message]"}
    }
    error "no case of the report has the ID $id"
}

source [file join [file dirname [file normalize [info script]]] spec-check-pages.tcl]

if {[info exists argv0] && [file normalize $argv0] eq [file normalize [info script]]} {
    set n [dict create make 3 page 2 check 2 checks 2 find 3]
    set verb [lindex $argv 0]
    if {![dict exists $n $verb] || [llength $argv] < [dict get $n $verb]} {
        puts stderr "usage: spec-page.tcl make REPORT OUTDIR -commit REV -suite REV -date YYYY-MM-DD ?-catalogue FILE? ?-previous FILE?\n       spec-page.tcl page OUTDIR\n       spec-page.tcl check OUTDIR\n       spec-page.tcl checks OUTDIR ?ID ...?\n       spec-page.tcl find ID REPORT"
        exit 2
    }
    fconfigure stdout -encoding utf-8
    if {[catch {page::$verb {*}[lrange $argv 1 end]} out]} {
        puts stderr "spec-page: $out"
        exit 1
    }
    puts $out
}
