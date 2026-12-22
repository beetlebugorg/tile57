# What each attribute of a feature does to its drawing.
#
#   symbology::labeffect::start JOB     ;# begins a job, and ends the one before
#   symbology::labeffect::step ?END?    ;# calls the rules until the time END (clock
#                                       ;# milliseconds), at least one time; 1 while
#                                       ;# there is more to do
#   symbology::labeffect::cancel        ;# ends the job
#   symbology::labeffect::result        ;# the answer of the last complete job, or ""
#   symbology::labeffect::rank EFFECT   ;# 0, 1, or 2: the key rank, or the place for its kind
#
# JOB is a dict:
#
#   model     the model of labmodel (symbology::labmodel::snapshot)
#   id        the feature
#   infos     {ACRONYM INFO ...}: its attributes, with the dicts of engine::attributes
#   all       1 when a value can change the S-101 class of the feature
#   mariner   the mariner settings
#   other     the same settings with the other kind of point symbols
#   more      a list of more settings, which can make the rules read more
#   portray   a command. It gets a description and settings, and gives the
#             dict of engine::labPortray.
#
# The answer is a dict: ACRONYM -> EFFECT, a dict with the key kind.
#
#   now       another value gives other instructions
#   symbols   only with the settings of `other`
#   with      only with another value of the attribute of the key by: the key
#             value has an example. The kind symbols can have the two keys too.
#   read      the rules read it, or a complex attribute that has it, and no
#             value of the job gives a change
#   none      no run of the job reads it, and no value gives a change
#
# An attribute with fixed values also has the key same: the values that
# draw the same as the value now.
#
# The algorithm: the rules run for the feature as it is, and one time for
# each value of each attribute. Two runs draw the same when the instructions
# of all their features are equal. An attribute that no trace reads needs no
# run of its values, unless a value can change the S-101 class. The trace of
# each run counts, because one value can make a rule read another attribute.
# An attribute that changed nothing gets a second try: its values with each
# different drawing that one other value gave.
#
# A text, a number, and a list have no end of values. The job tries those of
# the presets and a few more, so it says "read" and never "none" for them
# when a rule reads them.
#
# A run is slow for a frame of the screen, so the job stops between two runs.
# It is no coroutine, which the web build does not have: a step starts the
# job from its first line again, and the log gives the runs that it has
# already. The runs also stay in a memory with the description and the
# settings as the key, for the next job.
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::labeffect {
    # {SPEC MARINER} -> {DRAWING READS}. DRAWING is a number for one text of
    # instructions, or "" for a run that failed. READS is a dict of paths.
    variable memory {}
    variable drawings {}
    variable limit 4000
    variable answer {}
    # The job, or "" with no job. The log has its runs in order, and at is
    # the next one. The step ends at the time end when it made a run.
    variable current {}
    variable log {}
    variable at 0
    variable end 0
    variable made 0
    # The most drawings that the second try of one attribute starts from.
    variable contexts 12
    # Acronym -> its values in the presets.
    variable pool {}
}

proc symbology::labeffect::start {job} {
    variable answer
    variable memory
    variable drawings
    variable limit
    variable current
    cancel
    set answer {}
    if {[dict size $memory] > $limit} {
        set memory {}
        set drawings {}
    }
    set current $job
    return
}

proc symbology::labeffect::cancel {} {
    variable current {}
    variable log {}
    return
}

proc symbology::labeffect::step {{until 0}} {
    variable current
    variable at 0
    variable end $until
    variable made 0
    if {$current eq ""} {return 0}
    try {
        Run $current
    } trap {SYMBOLOGY LATER} {} {
        return 1
    }
    cancel
    return 0
}

proc symbology::labeffect::result {} {
    variable answer
    return $answer
}

proc symbology::labeffect::rank {effect} {
    if {$effect eq ""} {return 0}
    if {[dict exists $effect rank]} {return [dict get $effect rank]}
    return [dict get {now 0 read 0 symbols 1 with 1 none 2} [dict get $effect kind]]
}

# ---- one run ------------------------------------------------------------------

# The run of the feature with CHANGES (ACRONYM VALUE ...): {DRAWING READS}.
proc symbology::labeffect::Try {job changes mariner} {
    variable memory
    variable drawings
    variable log
    variable at
    variable end
    variable made
    set i $at
    incr at
    if {$i < [llength $log]} {return [lindex $log $i]}
    set spec [symbology::labmodel::variant [dict get $job model] [dict get $job id] $changes]
    set key [list $spec $mariner]
    if {![dict exists $memory $key]} {
        if {$made && [clock milliseconds] >= $end} {throw {SYMBOLOGY LATER} "the time of the step is over"}
        set made 1
        if {[catch {{*}[dict get $job portray] $spec $mariner} result]} {
            set run {{} {}}
        } else {
            set text [lmap f [dict get $result features] {dict get $f instructions}]
            if {![dict exists $drawings $text]} {dict set drawings $text [dict size $drawings]}
            set run [list [dict get $drawings $text] [Paths $result [dict get $job id]]]
        }
        dict set memory $key $run
    }
    set run [dict get $memory $key]
    lappend log $run
    return $run
}

# The S-101 attributes that the rules read, as paths with dots. The ground
# area counts only for itself.
proc symbology::labeffect::Paths {result id} {
    set out {}
    foreach f [dict get $result features] {
        if {$id ne "below" && [dict get $f id] eq "below"} continue
        foreach e [dict get $f trace] {
            if {[dict get $e event] eq "attr"} {dict set out [path $e] 1}
        }
    }
    return $out
}

# The path of a read: "rhythmOfLight:1" with the code signalPeriod gives
# "rhythmOfLight.signalPeriod".
proc symbology::labeffect::path {event} {
    set path [regsub -all {[:\[][0-9]+\]?} [dict get $event path] {}]
    set path [string trim [string map {; . / .} $path] .]
    return [string trim $path.[string trimleft [dict get $event code] !] .]
}

# 1 when a run read the attribute. With OPEN, a read of a complex attribute
# that has it counts too: with no value, the rule stops there.
proc symbology::labeffect::Read {info reads {open 0}} {
    foreach p [dict get $info s101] {
        if {[dict exists $reads $p]} {return 1}
        while {$open && [set i [string last . $p]] > 0} {
            set p [string range $p 0 $i-1]
            if {[dict exists $reads $p]} {return 1}
        }
    }
    return 0
}

# ---- the values -----------------------------------------------------------------

# The values to try for an attribute, without NOW. An empty value is last.
proc symbology::labeffect::Values {info now} {
    variable pool
    if {$pool eq ""} {
        foreach p [symbology::labdata presets] {
            foreach f [dict get [symbology::labdata preset $p] features] {
                foreach {a v} [lindex $f 2] {
                    if {![dict exists $pool $a] || $v ni [dict get $pool $a]} {dict lappend pool $a $v}
                }
            }
        }
    }
    set a [dict get $info acronym]
    set list [dict keys [dict get $info values]]
    if {[dict get $info type] ne "enum" && [dict exists $pool $a]} {
        set list [concat [dict get $pool $a] $list]
    }
    switch -- [dict get $info type] {
        enum - list {}
        integer - float {lappend list 0 1 7 45 500 30000}
        default {
            if {[symbology::labmodel::date $a]} {
                lappend list 20200131 20990131 --0131
            } else {
                lappend list A 1 (2)
            }
        }
    }
    set out {}
    foreach v $list {
        if {$v ne $now && $v ni $out && [symbology::labmodel::check $info $v] eq ""} {lappend out $v}
    }
    if {$now ne ""} {lappend out {}}
    return $out
}

# ---- the job ----------------------------------------------------------------------

proc symbology::labeffect::Run {job} {
    variable answer
    variable contexts
    set mariner [dict get $job mariner]
    set other [dict get $job other]
    set infos [dict get $job infos]
    set attrs [symbology::labmodel::attrs [dict get $job model] [dict get $job id]]
    lassign [Try $job {} $mariner] base seen
    # The rules fail for the feature as it is: there is no answer.
    if {$base eq ""} return
    lassign [Try $job {} $other] otherbase reads
    set seen [dict merge $seen $reads]
    foreach m [dict get $job more] {set seen [dict merge $seen [lindex [Try $job {} $m] 1]]}

    # {ACRONYM VALUE DRAWING READS KIND} of the runs with other instructions.
    # KIND is now for the settings of the job, and symbols for the others.
    set runs {}
    set out {}
    set todo {}
    set tried {}
    dict for {a info} $infos {
        if {[dict get $info source] eq "dropped"} {
            dict set out $a {kind none}
        } else {
            lappend todo $a
        }
    }
    # A value can make the rules read an attribute that no run read before.
    # So the list goes round until a round has no new attribute.
    for {set go 1} {$go} {} {
        set go 0
        foreach a $todo {
            set info [dict get $infos $a]
            if {[dict exists $tried $a]} continue
            if {![dict get $job all] && [dict get $info source] eq "catalogue" && ![Read $info $seen 1]} continue
            dict set tried $a 1
            set go 1
            set now [expr {[dict exists $attrs $a] ? [dict get $attrs $a] : ""}]
            set same {}
            foreach {kind settings from} [list now $mariner $base symbols $other $otherbase] {
                foreach v [Values $info $now] {
                    lassign [Try $job [list $a $v] $settings] drawing reads
                    set seen [dict merge $seen $reads]
                    if {$drawing eq $from} {
                        if {$kind eq "now"} {lappend same $v}
                    } elseif {$drawing ne ""} {
                        lappend runs [list $a $v $drawing $reads $kind]
                        if {![dict exists $out $a]} {dict set out $a [dict create kind $kind]}
                    }
                }
            }
            if {[dict exists $out $a] && [dict get $out $a kind] eq "now" && [dict get $info type] eq "enum"} {
                dict set out $a same $same
            }
        }
    }
    foreach a $todo {
        if {[dict exists $out $a]} continue
        set info [dict get $infos $a]
        set now [expr {[dict exists $attrs $a] ? [dict get $attrs $a] : ""}]
        foreach {kind settings} [list now $mariner symbols $other] {
            set done {}
            foreach run $runs {
                lassign $run by value from reads of
                if {$of ne $kind || $by eq $a || $from in $done || ![Read $info $reads 1]} continue
                lappend done $from
                if {[llength $done] > $contexts} break
                foreach v [Values $info $now] {
                    lassign [Try $job [list $by $value $a $v] $settings] drawing reads
                    set seen [dict merge $seen $reads]
                    if {$drawing ni [list {} $from]} {
                        dict set out $a [dict create kind [expr {$kind eq "now" ? "with" : $kind}] by $by value $value]
                        break
                    }
                }
                if {[dict exists $out $a]} break
            }
            if {[dict exists $out $a]} break
        }
        if {![dict exists $out $a]} {
            dict set out $a [dict create kind [expr {[Read $info $seen 1] ? "read" : "none"}]]
        }
    }
    set answer $out
    return
}
