# The spec DSL. It names no engine. An adapter gives the verbs of
# spec/ADAPTER.md in the namespace ::adapter, and a runner gives these hooks:
#
#   spec::_emit SUITE CLAUSE TITLE SOURCE STATUS MESSAGE  - report one case
#   spec::_cell NAME   - the path of a cell in the cell folders
#   spec::_data REL    - the path of REL below the spec data root, or ""
#
# A case:
#
#   spec SUITE CLAUSE TITLE ?-level LEVEL? ?-requires {Q ...}? \
#       ?-source TEXT? ?-setup SCRIPT? BODY
#
# SUITE is the specification (S-101PC, S-52, S-64). CLAUSE is the clause,
# the rule, or the test case of that specification. -level is data,
# portrayal (the default), or pixels. -requires names extra questions, as
# ids (the features by ID). When the adapter does not answer the level or
# a question, the case is n/a. -source names the case that the test comes
# from, for example "S-64 3.1.2". -setup holds the input: the cell and the
# mariner settings. BODY holds the checks. Both run in the namespace ::case,
# which has the verbs below.

namespace eval spec {
    # The item fields that a case selected on and the adapter does not fill.
    variable unchecked {}
}
namespace eval case {}

proc spec {suite clause title args} {
    set body [lindex $args end]
    set opts [lrange $args 0 end-1]
    set source ""
    set setup ""
    set level portrayal
    set requires {}
    foreach {k v} $opts {
        switch -- $k {
            -source { set source $v }
            -setup { set setup $v }
            -level { set level $v }
            -requires { set requires $v }
            default { error "bad option \"$k\": must be -level, -requires, -source, or -setup" }
        }
    }
    if {$level ni {data portrayal pixels}} { error "bad level \"$level\": must be data, portrayal, or pixels" }
    foreach q [concat [list $level] $requires] {
        if {$q ni [adapter::levels]} {
            spec::_emit $suite $clause $title $source na "the adapter does not answer $q"
            return
        }
    }
    adapter::reset
    set status pass
    set msg ""
    set ::spec::unchecked {}
    set code [catch {
        namespace eval ::case $setup
        namespace eval ::case $body
    } res opt]
    if {$code == 1} {
        set ec [dict get $opt -errorcode]
        if {[lindex $ec 0] eq "SPEC" && [lindex $ec 1] eq "SKIP"} {
            set status skip
        } elseif {[regexp {key "([^"]+)" not known in dictionary} $res -> key] && $key ni [adapter::fields]} {
            # The case asserts on an item field that the adapter does not fill.
            set status na
            set res "the adapter does not fill the field $key"
        } else {
            set status fail
        }
        set msg $res
    } elseif {[llength $::spec::unchecked]} {
        set msg "not checked: [join [lsort -unique $::spec::unchecked] {, }]"
    }
    adapter::reset
    spec::_emit $suite $clause $title $source $status $msg
}

# assert EXPR ?MESSAGE?: the case fails when EXPR is false.
proc case::assert {cond {message ""}} {
    if {![uplevel 1 [list expr $cond]]} {
        if {$message eq ""} { set message "assert failed: $cond" }
        return -code error -errorcode {SPEC FAIL} $message
    }
}

# skip REASON: the case is skipped.
proc case::skip {reason} {
    return -code error -errorcode {SPEC SKIP} $reason
}

# needs REL: the path of REL below the spec data root. The case is skipped
# when the data is not there.
proc case::needs {rel} {
    set p [spec::_data $rel]
    if {$p eq ""} { skip "needs $rel" }
    return $p
}

# cell NAME: build the cell NAME (a .000 file of the cell folders) with
# the system under test.
proc case::cell {name} {
    adapter::build [spec::_cell $name]
}

# mariner DICT: set the mariner settings, by the names of the context
# parameters of the S-101 Portrayal Catalogue (SafetyContour, FourShades...).
proc case::mariner {settings} {
    adapter::mariner $settings
}

# Pos ARGS: the position and the scale of -at {LON LAT} -scale DENOMINATOR.
proc case::Pos {args} {
    set at {}
    set scale ""
    foreach {k v} $args {
        switch -- $k {
            -at { set at $v }
            -scale { set scale $v }
            default { error "bad option \"$k\": must be -at or -scale" }
        }
    }
    if {[llength $at] != 2 || $scale eq ""} { error "need -at {lon lat} -scale DENOMINATOR" }
    return [list {*}$at $scale]
}

# display -at {LON LAT} -scale DENOMINATOR: the items that the display
# shows at the position, at the scale 1:DENOMINATOR, in drawing order. Each
# item is a dict {kind K id ID color TOKEN viewingGroup VG priority P plane
# PLANE class ACRONYM}. The kinds are fill, pattern, symbol, line, and text.
proc case::display {args} {
    adapter::display {*}[Pos {*}$args]
}

# data -at {LON LAT} -scale DENOMINATOR: the features at the position, as
# dicts {class ACRONYM prim P attrs DICT}.
proc case::data {args} {
    adapter::data {*}[Pos {*}$args]
}

# pick ITEMS ?KEY VALUE ...?: the items with each KEY equal to VALUE. The
# color of an item is a list of colour tokens (the tokens that share its
# RGB), and it matches when VALUE is one of them. A KEY that the adapter
# does not fill (adapter::fields) selects nothing out: the case notes it as
# not checked.
proc case::pick {items args} {
    set fields [adapter::fields]
    set keys {}
    foreach {k v} $args {
        if {$k in $fields} { lappend keys $k $v } else { lappend ::spec::unchecked $k }
    }
    set out {}
    foreach item $items {
        set ok 1
        foreach {k v} $keys {
            if {![dict exists $item $k]} { set ok 0; break }
            set have [dict get $item $k]
            if {$k eq "color"} {
                if {$v ni $have} { set ok 0; break }
            } elseif {$have ne $v} { set ok 0; break }
        }
        if {$ok} { lappend out $item }
    }
    return $out
}

# shows ITEMS ?KEY VALUE ...?: true when an item has each KEY equal to VALUE.
proc case::shows {items args} {
    expr {[llength [pick $items {*}$args]] > 0}
}

# The questions by ID (-requires ids).
#
# features ?-class ACRONYM? ?-prim point|line|area? ?-where {ATTR VALUE ...}?:
# the IDs of the features of the cell that match.
proc case::features {args} {
    set class ""
    set prim ""
    set where {}
    foreach {k v} $args {
        switch -- $k {
            -class { set class $v }
            -prim { set prim $v }
            -where { set where $v }
            default { error "bad option \"$k\": must be -class, -prim, or -where" }
        }
    }
    set out {}
    foreach f [adapter::features] {
        if {$class ne "" && [dict get $f class] ne $class} continue
        if {$prim ne "" && [dict get $f prim] ne $prim} continue
        set attrs [dict get $f attrs]
        set ok 1
        foreach {a v} $where {
            if {![dict exists $attrs $a] || [dict get $attrs $a] != $v} { set ok 0; break }
        }
        if {$ok} { lappend out [dict get $f id] }
    }
    return $out
}

# feature -class ... : the one feature that matches. It is an error when
# no feature or more than one feature matches.
proc case::feature {args} {
    set ids [features {*}$args]
    if {[llength $ids] != 1} {
        return -code error -errorcode {SPEC FAIL} "[llength $ids] features match \"$args\": need 1"
    }
    return [lindex $ids 0]
}

# attrs ID: the S-57 attributes of a feature, as a dict.
proc case::attrs {id} {
    foreach f [adapter::features] {
        if {[dict get $f id] == $id} { return [dict get $f attrs] }
    }
    error "no feature $id"
}

# portray ID: the S-101 drawing instructions of a feature, as a list of
# {KEY VALUE} pairs in their order.
proc case::portray {id} {
    adapter::portray $id
}

# query LON LAT ?ZOOM?: the pick report at a position, as a list of dicts
# {class ACRONYM attrs DICT} (S-52 10.8).
proc case::query {lon lat {zoom 14}} {
    adapter::query $lon $lat $zoom
}

# instr INSTRUCTIONS KEY: the values of KEY, in order.
proc case::instr {di key} {
    set out {}
    foreach pair $di {
        if {[lindex $pair 0] eq $key} { lappend out [lindex $pair 1] }
    }
    return $out
}

# has INSTRUCTIONS KEY ?VALUE?: true when the instructions have KEY (with VALUE).
proc case::has {di key args} {
    foreach v [instr $di $key] {
        if {[llength $args] == 0 || $v eq [lindex $args 0]} { return 1 }
    }
    return 0
}

# state INSTRUCTIONS KEY TARGETKEY TARGETVALUE: the value of the state KEY
# (ViewingGroup, DrawingPriority...) in force at the instruction
# TARGETKEY:TARGETVALUE.
proc case::state {di key tkey tvalue} {
    set cur ""
    foreach pair $di {
        lassign $pair k v
        if {$k eq $key} { set cur $v }
        if {$k eq $tkey && $v eq $tvalue} { return $cur }
    }
    error "no $tkey:$tvalue"
}
