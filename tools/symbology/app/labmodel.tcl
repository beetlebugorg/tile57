# The model of the feature editor: the features at one place, the edits,
# undo and redo, the checks of the values, and the cell description that
# the engine portrays.
#
#   symbology::labmodel::open PRESET      ;# starts with a preset; clears undo
#   symbology::labmodel::blank CLASS      ;# starts with one feature with no attributes: the preset "none"
#   symbology::labmodel::get KEY          ;# preset class ground zoom sel features
#   symbology::labmodel::features         ;# the feature dicts, the ground area last
#   symbology::labmodel::feature ID       ;# {id class prim attrs first}
#   symbology::labmodel::select ID
#   symbology::labmodel::set ID ACR VALUE ;# an empty value removes the attribute
#   symbology::labmodel::add CLASS        ;# the ID of the new feature
#   symbology::labmodel::remove ID
#   symbology::labmodel::prim ID PRIM     ;# P, L, A, or S
#   symbology::labmodel::ground TOKEN     ;# usual, or a depth band, or LANDA
#   symbology::labmodel::undo|redo|reset  ;# 1 when the model changed
#   symbology::labmodel::place            ;# {LON LAT} of the features
#   symbology::labmodel::spec             ;# the JSON text for the engine
#   symbology::labmodel::snapshot         ;# the model, for attrs and variant
#   symbology::labmodel::attrs MODEL ID   ;# the attributes of a feature of it
#   symbology::labmodel::variant MODEL ID CHANGES ;# the JSON text with other values (ACR VALUE ...)
#   symbology::labmodel::check INFO VALUE ;# "" or the fault of a value
#   symbology::labmodel::diff OLD NEW     ;# {{MARK KEY VALUE OLDVALUE} ...}
#
# The ground is a feature too: a depth area (DEPARE) or a land area
# (LNDARE) with the ID "below". It covers the full picture, so the rules
# read a real depth below the feature. Its attributes can change like the
# attributes of each other feature.
#
# Undo has one step for each edit. Edits of the same attribute that follow
# each other are one step, until `settle` ends the step.
#
# INFO is an attribute dict of engine::attributes, with the keys acronym,
# name, type, unit, and values.
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::labmodel {
    variable model {}
    variable undone {}
    variable done {}
    variable first {}
    # The attribute of the last edit, or "": the next edit of it is in the
    # same undo step.
    variable open {}

    # The place of the features. The ground area is 1 degree to each side.
    variable lon -76.49
    variable lat 38.9

    # The default depths of the grounds, in metres: {DRVAL1 DRVAL2}, for
    # the default contours of 2, 10, and 30 m.
    variable bands {DEPIT {-2 0} DEPVS {0 2} DEPMS {2 10} DEPMD {10 30} DEPDW {30 100}}

    # Acronym -> {MIN MAX STEP}. No MAX: "".
    variable ranges {
        SECTR1 {0 360 5} SECTR2 {0 360 5} ORIENT {0 360 5}
        SIGPER {0 {} 1} VALNMR {0 {} 1} MLTYLT {1 {} 1} ESTRNG {0 {} 1}
        SCAMIN {1 {} 1000} SCAMAX {1 {} 1000} RADIUS {0 {} 1}
        HORLEN {0 {} 1} HORWID {0 {} 1} HORCLR {0 {} 1} HORACC {0 {} 1}
        VERLEN {0 {} 1} VERCLR {0 {} 1} VERCCL {0 {} 1} VERCOP {0 {} 1} VERCSA {0 {} 1}
        VERACC {0 {} 0.1} POSACC {0 {} 1} SOUACC {0 {} 0.1} BURDEP {0 {} 0.5}
        SIGFRQ {0 {} 100} LIFCAP {0 {} 1} CURVEL {0 {} 0.5}
        DRVAL1 {{} {} 1} DRVAL2 {{} {} 1} VALSOU {{} {} 0.5} VALDCO {{} {} 1}
    }
    # The areas that cover the seabed and the land with no overlap (S-57:
    # Group 1). The ground area has a hole at the place of such an area.
    variable cover {DEPARE DRGARE FLODOC HULKES LNDARE PONTON UNSARE}
    variable shape {-600 -400 600 -400 600 250 300 450 -600 450 -600 -400}
    variable dates {DATSTA DATEND PERSTA PEREND SORDAT SURSTA SUREND CPDATE NMDATE RECDAT}
}

# ---- the start ----------------------------------------------------------------

proc symbology::labmodel::open {preset} {
    ::set p [symbology::labdata preset $preset]
    Start [dict create preset $preset class [dict get $p class] \
        ground usual usual [dict get $p ground] zoom [dict get $p zoom] sel f1 next 1 features {}] \
        [dict get $p features]
}

proc symbology::labmodel::blank {class} {
    ::set info [symbology::labdata class $class]
    ::set prim P
    if {$info ne ""} {::set prim [string index [dict get $info prims] 0]}
    ::set usual DEPMD
    if {$info ne "" && [dict get $info group] eq "Land"} {::set usual LANDA}
    Start [dict create preset none class $class ground usual usual $usual zoom 14 sel f1 next 1 features {}] \
        [list [list $class $prim {}]]
}

proc symbology::labmodel::Start {m list} {
    variable model
    variable done
    variable undone
    variable first
    variable open
    ::set features {}
    ::set n 0
    foreach f $list {
        lassign $f class prim attrs
        lappend features [Feature f[incr n] $class $prim $attrs]
    }
    lappend features [Below [dict get $m usual]]
    dict set m features $features
    dict set m next [incr n]
    ::set model $m
    ::set first $m
    ::set done {}
    ::set undone {}
    ::set open {}
    return
}

# One feature. "first" has the attributes at the start, for the mark of a
# changed attribute.
proc symbology::labmodel::Feature {id class prim attrs} {
    dict create id $id class $class prim $prim attrs $attrs first $attrs
}

proc symbology::labmodel::Below {token} {
    variable bands
    if {$token eq "LANDA"} {return [Feature below LNDARE A {}]}
    lassign [dict get $bands $token] v1 v2
    return [Feature below DEPARE A [list DRVAL1 $v1 DRVAL2 $v2]]
}

# ---- read ---------------------------------------------------------------------

proc symbology::labmodel::ready {} {
    variable model
    expr {$model ne ""}
}

proc symbology::labmodel::get {key} {
    variable model
    if {$model eq ""} {return {}}
    return [dict get $model $key]
}

proc symbology::labmodel::features {} {
    return [get features]
}

proc symbology::labmodel::feature {id} {
    foreach f [features] {
        if {[dict get $f id] eq $id} {return $f}
    }
    return {}
}

proc symbology::labmodel::value {id acronym} {
    ::set f [feature $id]
    if {$f ne "" && [dict exists $f attrs $acronym]} {return [dict get $f attrs $acronym]}
    return {}
}

# 1 when the attribute has another value than at the start.
proc symbology::labmodel::changed {id acronym} {
    ::set f [feature $id]
    ::set now {}
    ::set was {}
    if {[dict exists $f attrs $acronym]} {::set now [dict get $f attrs $acronym]}
    if {[dict exists $f first $acronym]} {::set was [dict get $f first $acronym]}
    expr {$now ne $was}
}

# 1 when the model is not as it was at the start.
proc symbology::labmodel::modified {} {
    variable model
    variable first
    foreach k {features ground} {
        if {[dict get $model $k] ne [dict get $first $k]} {return 1}
    }
    return 0
}

# The token of the ground: a depth band, LANDA, or "" when the depth area
# has other depths than the bands.
proc symbology::labmodel::token {} {
    variable bands
    ::set f [feature below]
    if {$f eq ""} {return {}}
    if {[dict get $f class] eq "LNDARE"} {return LANDA}
    ::set a [dict get $f attrs]
    dict for {token band} $bands {
        lassign $band v1 v2
        if {[dict exists $a DRVAL1] && [dict exists $a DRVAL2]
                && [dict get $a DRVAL1] eq $v1 && [dict get $a DRVAL2] eq $v2} {return $token}
    }
    return {}
}

# ---- edit -----------------------------------------------------------------------

# Puts the model in the undo list before an edit. KEY names the edit: an
# edit with the key of the last one is a part of its step.
proc symbology::labmodel::Step {{key {}}} {
    variable model
    variable done
    variable undone
    variable open
    ::set undone {}
    if {$key ne "" && $key eq $open} return
    lappend done $model
    ::set open $key
}

# Ends the undo step of the last edit.
proc symbology::labmodel::settle {} {
    variable open
    ::set open {}
}

proc symbology::labmodel::Index {id} {
    ::set i 0
    foreach f [features] {
        if {[dict get $f id] eq $id} {return $i}
        incr i
    }
    error "no feature \"$id\""
}

proc symbology::labmodel::select {id} {
    variable model
    Index $id
    dict set model sel $id
    settle
    return $id
}

proc symbology::labmodel::set {id acronym value} {
    variable model
    if {[value $id $acronym] eq $value} {return 0}
    Step [list $id $acronym]
    ::set i [Index $id]
    ::set features [dict get $model features]
    ::set f [lindex $features $i]
    if {$value eq ""} {dict unset f attrs $acronym} else {dict set f attrs $acronym $value}
    dict set model features [lreplace $features $i $i $f]
    return 1
}

# A new feature at the same place, with a few usual values. The light and
# the topmark take the colour of the main feature.
proc symbology::labmodel::add {class} {
    variable model
    Step
    ::set main [lindex [features] 0]
    ::set colour {}
    if {[dict exists $main attrs COLOUR]} {
        ::set colour [lindex [split [dict get $main attrs COLOUR] ,] 0]
    }
    ::set attrs {}
    switch -- $class {
        LIGHTS {
            ::set attrs [list COLOUR [expr {$colour in {1 3 4 6} ? $colour : 1}] LITCHR 2 SIGGRP (1) SIGPER 4]
        }
        TOPMAR - DAYMAR {
            ::set shape [dict get {TOPMAR 7 DAYMAR 19} $class]
            if {$class eq "TOPMAR"} {
                switch -- [dict get $main class] {
                    BOYLAT - BCNLAT {::set shape [expr {[value [dict get $main id] CATLAM] eq "2" ? 1 : 5}]}
                    BOYCAR - BCNCAR {
                        ::set c [value [dict get $main id] CATCAM]
                        if {[dict exists {1 13 2 11 3 14 4 10} $c]} {
                            ::set shape [dict get {1 13 2 11 3 14 4 10} $c]
                        }
                        ::set colour 2
                    }
                    BOYISD - BCNISD {::set shape 4; ::set colour 2}
                    BOYSAW - BCNSAW {::set shape 3; ::set colour 3}
                }
            }
            ::set attrs [list TOPSHP $shape]
            if {$colour ne ""} {lappend attrs COLOUR $colour}
        }
        FOGSIG {::set attrs {CATFOG 10}}
        RTPBCN {::set attrs {CATRTB 2 SIGGRP (K)}}
        LNDMRK {::set attrs {CATLMK 17 FUNCTN 33}}
        BOYSPP {::set attrs {BOYSHP 4 COLOUR 6}}
        BCNSPP {::set attrs {BCNSHP 1 COLOUR 6}}
        RESARE {::set attrs {RESTRN 1}}
    }
    ::set info [symbology::labdata class $class]
    ::set prim P
    if {$info ne ""} {::set prim [string index [dict get $info prims] 0]}
    ::set id f[dict get $model next]
    dict incr model next
    ::set f [Feature $id $class $prim $attrs]
    dict set f first {}
    dict set model features [linsert [features] end-1 $f]
    dict set model sel $id
    return $id
}

# The main feature and the ground area stay.
proc symbology::labmodel::removable {id} {
    ::set i [Index $id]
    expr {$i > 0 && $id ne "below"}
}

proc symbology::labmodel::remove {id} {
    variable model
    if {![removable $id]} {return 0}
    Step
    ::set i [Index $id]
    dict set model features [lreplace [features] $i $i]
    dict set model sel [dict get [lindex [features] [expr {$i - 1}]] id]
    return 1
}

proc symbology::labmodel::prim {id prim} {
    variable model
    ::set i [Index $id]
    ::set f [lindex [features] $i]
    if {[dict get $f prim] eq $prim} {return 0}
    Step
    dict set f prim $prim
    dict set model features [lreplace [features] $i $i $f]
    return 1
}

# Puts the area of a ground below the features. The same ground again puts
# back its depths when an edit changed them.
proc symbology::labmodel::ground {token} {
    variable model
    ::set below [Below [expr {$token eq "usual" ? [dict get $model usual] : $token}]]
    if {[dict get $model ground] eq $token && [Same [feature below] $below]} {return 0}
    Step
    dict set model ground $token
    dict set model features [lreplace [features] end end $below]
    return 1
}

# 1 when two features have the same class and the same attributes, in any
# order.
proc symbology::labmodel::Same {a b} {
    expr {[dict get $a class] eq [dict get $b class]
        && [lsort -stride 2 [dict get $a attrs]] eq [lsort -stride 2 [dict get $b attrs]]}
}

proc symbology::labmodel::undo {} {
    variable model
    variable done
    variable undone
    if {![llength $done]} {return 0}
    lappend undone $model
    Restore [lindex $done end]
    ::set done [lrange $done 0 end-1]
    return 1
}

proc symbology::labmodel::redo {} {
    variable model
    variable done
    variable undone
    if {![llength $undone]} {return 0}
    lappend done $model
    Restore [lindex $undone end]
    ::set undone [lrange $undone 0 end-1]
    return 1
}

# The selection stays when the feature is still there.
proc symbology::labmodel::Restore {m} {
    variable model
    ::set sel [dict get $model sel]
    ::set model $m
    if {[feature $sel] ne ""} {dict set model sel $sel}
    settle
}

# Back to the start, as one undo step.
proc symbology::labmodel::reset {} {
    variable model
    variable first
    if {![modified]} {return 0}
    Step
    Restore $first
    return 1
}

proc symbology::labmodel::can {what} {
    variable done
    variable undone
    expr {[llength [dict get [dict create undo $done redo $undone] $what]] > 0}
}

# ---- the cell description -------------------------------------------------------

proc symbology::labmodel::Json {text} {
    ::set out {}
    foreach c [split $text {}] {
        scan $c %c n
        if {$c in {\" \\}} {
            append out \\$c
        } elseif {$n < 32} {
            append out [format {\u%04x} $n]
        } else {
            append out $c
        }
    }
    return "\"$out\""
}

# The middle of the features: {LON LAT}.
proc symbology::labmodel::place {} {
    variable lon
    variable lat
    list $lon $lat
}

# A point at E, N metres from the middle.
proc symbology::labmodel::At {e n} {
    variable lon
    variable lat
    format {[%.7f,%.7f]} [expr {$lon + $e / (111320.0 * cos($lat * acos(-1) / 180))}] \
        [expr {$lat + $n / 111320.0}]
}

proc symbology::labmodel::Points {list} {
    ::set out {}
    foreach {e n} $list {lappend out [At $e $n]}
    return $out
}

# {PRIM GEOMETRY} of the description, for a letter of labdata.
proc symbology::labmodel::Geometry {id prim} {
    variable lon
    variable lat
    variable cover
    variable shape
    if {$id eq "below"} {
        ::set list {}
        foreach {x y} {-1 -1 1 -1 1 1 -1 1 -1 -1} {
            lappend list [format {[%.7f,%.7f]} [expr {$lon + $x}] [expr {$lat + $y}]]
        }
        ::set rings "\[[join $list ,]\]"
        foreach f [lrange [features] 0 end-1] {
            if {[dict get $f class] in $cover && [dict get $f prim] eq "A"} {
                # The points of a hole go the other way.
                append rings ",\[[join [lreverse [Points $shape]] ,]\]"
                break
            }
        }
        return [list area "\[$rings\]"]
    }
    switch -- $prim {
        P {return [list point "\[[At 0 0]\]"]}
        L {return [list line "\[[join [Points {-600 -300 -200 100 250 -50 600 300}] ,]\]"]}
        A {return [list area "\[\[[join [Points $shape] ,]\]\]"]}
        S {
            ::set list {}
            foreach {e n d} {-350 -100 4.2 0 120 7 350 -100 13} {
                lappend list "[string range [At $e $n] 0 end-1],$d\]"
            }
            return [list soundings "\[[join $list ,]\]"]
        }
    }
    error "bad geometry \"$prim\": must be P, L, A, or S"
}

# The relations: the first feature that can hold equipment is the master
# of each piece of equipment.
proc symbology::labmodel::relations {} {
    ::set master {}
    ::set slaves {}
    foreach f [features] {
        ::set class [dict get $f class]
        if {$master eq "" && [symbology::labdata master $class]} {::set master [dict get $f id]}
        if {[symbology::labdata equipment $class]} {lappend slaves [dict get $f id]}
    }
    if {$master eq ""} {return {}}
    return [lmap s $slaves {list $master $s}]
}

# The description of the features. The ground area is the first one. A
# picture has space for one text at a place, and the first feature gets it.
# FIRST is the ID of the feature that comes directly after the ground.
proc symbology::labmodel::spec {{first {}}} {
    ::set list {}
    ::set order [lrange [features] 0 end-1]
    if {$first ni {{} below}} {
        ::set order [concat [lsearch -all -inline -exact $order [feature $first]] \
            [lsearch -all -inline -not -exact $order [feature $first]]]
    }
    foreach f [concat [list [feature below]] $order] {
        lassign [Geometry [dict get $f id] [dict get $f prim]] prim geometry
        ::set attrs {}
        dict for {k v} [dict get $f attrs] {lappend attrs "[Json $k]:[Json $v]"}
        lappend list "{\"id\":[Json [dict get $f id]],\"class\":[Json [dict get $f class]],\"prim\":\"$prim\",\"geometry\":$geometry,\"attrs\":{[join $attrs ,]}}"
    }
    ::set rel {}
    foreach r [relations] {
        lassign $r m s
        lappend rel "{\"master\":[Json $m],\"slave\":[Json $s]}"
    }
    return "{\"description\":1,\"name\":\"TS5LAB00\",\"scale\":12000,\"features\":\[[join $list ,]\],\"relations\":\[[join $rel ,]\]}"
}

proc symbology::labmodel::snapshot {} {
    variable model
    return $model
}

proc symbology::labmodel::attrs {m id} {
    foreach f [dict get $m features] {
        if {[dict get $f id] eq $id} {return [dict get $f attrs]}
    }
    return {}
}

# The open model and its undo steps stay as they are. An empty value takes
# the attribute away.
proc symbology::labmodel::variant {m id changes} {
    variable model
    ::set keep $model
    dict set m features [lmap f [dict get $m features] {
        if {[dict get $f id] eq $id} {
            foreach {a v} $changes {
                if {$v eq ""} {dict unset f attrs $a} else {dict set f attrs $a $v}
            }
        }
        ::set f
    }]
    ::set model $m
    ::set code [catch spec text]
    ::set model $keep
    if {$code} {error $text}
    return $text
}

# ---- the checks -------------------------------------------------------------------

# {MIN MAX STEP} of a number.
proc symbology::labmodel::range {acronym} {
    variable ranges
    if {[dict exists $ranges $acronym]} {return [dict get $ranges $acronym]}
    return {{} {} 1}
}

proc symbology::labmodel::date {acronym} {
    variable dates
    expr {$acronym in $dates}
}

# The fault of a value, in one line for the field, or "". An empty value
# is good: the attribute is then not set.
proc symbology::labmodel::check {info value} {
    if {$value eq ""} return
    ::set a [dict get $info acronym]
    if {[regexp {[\x00-\x1f\x7f]} $value]} {return "$a has a control character."}
    ::set values [dict get $info values]
    switch -- [dict get $info type] {
        enum {
            if {![Code $value $values]} {return "$a has no value \"$value\". [Codes $values]"}
        }
        list {
            foreach v [split $value ,] {
                if {![Code $v $values]} {return "$a has no value \"$v\". [Codes $values]"}
            }
        }
        integer - float {
            ::set int [expr {[dict get $info type] eq "integer"}]
            if {$int && ![regexp {^[-+]?[0-9]+$} $value]} {
                return "$a must be a whole number."
            }
            if {![regexp {^[-+]?([0-9]+(\.[0-9]*)?|\.[0-9]+)$} $value]} {
                return "$a must be a number."
            }
            lassign [range $a] min max
            if {$min ne "" && $max ne "" && ($value < $min || $value > $max)} {
                return "$a must be $min to $max."
            }
            if {$min ne "" && $value < $min} {return "$a must be $min or more."}
        }
        default {
            if {[date $a] && ![Date $value]} {
                return "$a must be a date, such as 20260531, 202605, 2026, or --0531 for each year."
            }
            if {$a eq "SIGGRP" && ![regexp {^(\([0-9A-Z+]*\))+$} $value]} {
                return "SIGGRP must have its groups in brackets, such as (2) or (2+1)."
            }
        }
    }
    return
}

proc symbology::labmodel::Code {v values} {
    if {![regexp {^[0-9]+$} $v]} {return 0}
    if {![llength $values]} {return 1}
    dict exists $values $v
}

proc symbology::labmodel::Codes {values} {
    ::set codes [dict keys $values]
    if {![llength $codes]} {return "Use a code number."}
    ::set last [lindex $codes end]
    if {[llength $codes] == $last - [lindex $codes 0] + 1} {
        return "Use [lindex $codes 0] to $last."
    }
    if {[llength $codes] > 12} {return "Pick one from the list."}
    return "Use one of [join $codes {, }]."
}

proc symbology::labmodel::Date {v} {
    if {[regexp {^[0-9]{4}$} $v]} {return 1}
    if {![regexp {^(?:[0-9]{4}|--)([0-9]{2})([0-9]{2})?$} $v -> m d]} {return 0}
    scan $m %d m
    if {$m < 1 || $m > 12} {return 0}
    if {$d eq ""} {return 1}
    scan $d %d d
    expr {$d >= 1 && $d <= [lindex {31 29 31 30 31 30 31 31 30 31 30 31} $m-1]}
}

# The code of a text that a person typed in an enumerated field: "3",
# "3 red", "red", or the start of one name only. Any other text comes back
# as it is.
proc symbology::labmodel::code {values text} {
    ::set text [string trim $text]
    if {[regexp {^([0-9]+)( .*)?$} $text -> c]} {return $c}
    if {$text eq ""} return
    ::set hits {}
    dict for {c name} $values {
        if {[string equal -nocase $name $text]} {return $c}
        if {[string equal -nocase -length [string length $text] $text $name]} {lappend hits $c}
    }
    if {[llength $hits] == 1} {return [lindex $hits 0]}
    return $text
}

# ---- what changed -------------------------------------------------------------------

# The rows of the new instruction list with a mark: same, new, or changed.
# A row that is gone is there with the mark "removed". OLD and NEW are
# lists of {KEY VALUE}. A removed row and a new row with the same key at
# the same place are one "changed" row, with the old value.
proc symbology::labmodel::diff {old new} {
    ::set n [llength $old]
    ::set m [llength $new]
    # The length of the longest common list of the two ends.
    for {::set i $n} {$i >= 0} {incr i -1} {
        for {::set j $m} {$j >= 0} {incr j -1} {
            if {$i == $n || $j == $m} {
                ::set L($i,$j) 0
            } elseif {[lindex $old $i] eq [lindex $new $j]} {
                ::set L($i,$j) [expr {$L([expr {$i+1}],[expr {$j+1}]) + 1}]
            } else {
                ::set a $L([expr {$i+1}],$j)
                ::set b $L($i,[expr {$j+1}])
                ::set L($i,$j) [expr {$a > $b ? $a : $b}]
            }
        }
    }
    ::set out {}
    ::set gone {}
    ::set added {}
    ::set i 0
    ::set j 0
    while {$i < $n || $j < $m} {
        if {$i < $n && $j < $m && [lindex $old $i] eq [lindex $new $j]} {
            lappend out {*}[Pair $gone $added]
            ::set gone {}
            ::set added {}
            lappend out [list same {*}[lindex $new $j] {}]
            incr i
            incr j
        } elseif {$j >= $m || ($i < $n && $L([expr {$i+1}],$j) >= $L($i,[expr {$j+1}]))} {
            lappend gone [lindex $old $i]
            incr i
        } else {
            lappend added [lindex $new $j]
            incr j
        }
    }
    lappend out {*}[Pair $gone $added]
    return $out
}

proc symbology::labmodel::Pair {gone added} {
    ::set out {}
    foreach row $added {
        lassign $row key value
        ::set k [lsearch -exact -index 0 $gone $key]
        if {$k >= 0} {
            # The removed rows before the pair keep their place.
            foreach g [lrange $gone 0 $k-1] {lappend out [list removed {*}$g {}]}
            lappend out [list changed $key $value [lindex $gone $k 1]]
            ::set gone [lrange $gone $k+1 end]
        } else {
            lappend out [list new $key $value {}]
        }
    }
    foreach g $gone {lappend out [list removed {*}$g {}]}
    return $out
}
