# The grounds of the symbology app: the area colour under an item.
#
#   symbology::ground list                   ;# the six grounds: {token name} dicts
#   symbology::ground name TOKEN             ;# the plain name, such as "Deep water"
#   symbology::ground label TOKEN            ;# the name and the token: "Deep water (DEPDW)"
#   symbology::ground default KIND ID TABLE  ;# {token T source S text X}
#   symbology::ground next TOKEN ?-1?        ;# the next ground, or the one before
#
# TABLE is the list "items" of ground.json, each item a dict with the keys
# kind, id, ground, and source. The source is "charts" (the areas under each
# place of the item on all NOAA charts), "cases" (the areas under the real
# chart cases), or "rules" (the S-101 classes that draw the item). An item
# with no entry has the ground DEPDW and the source "none".
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::ground {
    namespace export list name label default next
    namespace ensemble create

    variable grounds {
        LANDA Land
        DEPIT Intertidal
        DEPVS {Very shallow water}
        DEPMS {Medium shallow water}
        DEPMD {Medium deep water}
        DEPDW {Deep water}
    }
    # The kind of a tab name -> the kind of ground.json.
    variable kinds {
        symbols symbol lines linestyle line linestyle linestyles linestyle
        patterns pattern
    }
}

proc symbology::ground::list {} {
    variable grounds
    set out {}
    dict for {t n} $grounds {
        lappend out [dict create token $t name $n]
    }
    return $out
}

proc symbology::ground::name {token} {
    variable grounds
    if {[dict exists $grounds $token]} {
        return [dict get $grounds $token]
    }
    error "no ground \"$token\""
}

proc symbology::ground::label {token} {
    return "[name $token] ($token)"
}

proc symbology::ground::default {kind id table} {
    variable grounds
    variable kinds
    if {[dict exists $kinds $kind]} {set kind [dict get $kinds $kind]}
    foreach e $table {
        if {![dict exists $e id] || [dict get $e id] ne $id} continue
        if {[dict exists $e kind] && [dict get $e kind] ne $kind} continue
        set t [dict get $e ground]
        if {![dict exists $grounds $t]} continue
        set s {}
        if {[dict exists $e source]} {set s [dict get $e source]}
        set n [string tolower [name $t]]
        switch -- $s {
            charts {set text "Usual: $n, from all NOAA charts"}
            cases {set text "Usual: $n, from a real chart"}
            rules {set text "Usual: $n, from the rules"}
            default {set text "Usual: $n"}
        }
        return [dict create token $t source $s text $text]
    }
    return [dict create token DEPDW source none \
        text "Usual: deep water (no data)"]
}

proc symbology::ground::next {token {step 1}} {
    variable grounds
    set tokens [dict keys $grounds]
    set i [lsearch -exact $tokens $token]
    set n [llength $tokens]
    if {$i < 0} {
        # From "usual" or an unknown token: the first ground forward, the
        # last ground back.
        return [lindex $tokens [expr {$step < 0 ? $n - 1 : 0}]]
    }
    return [lindex $tokens [expr {($i + ($step < 0 ? -1 : 1) + $n) % $n}]]
}
