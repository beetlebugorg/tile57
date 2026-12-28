# The route of the symbology app: the text after "#" in a link.
#
#   symbology::route parse TEXT ?IDS?  ;# the route dict; never an error
#   symbology::route of DICT           ;# the text of a route dict or a state
#
# The forms:
#
#   #symbols/BOYCAN11?palette=night&ground=DEPIT&page=charts&case=2
#   #lab/LIGHTS?preset=NAME
#   #inspector/US5NY1CM@-73.98,40.70,15
#   #inspector/@-73.98,40.70,15          ;# a place with no chart
#
# The heads are symbols, lines, patterns, colours, lab, and inspector.
# The route dict has the keys tab item palette ground page case preset lon
# lat zoom note. A key with no value in the text is the empty text. The
# default palette (day), the default ground (usual), and the default page
# (drawing) are also the empty text. The case is the number of the real chart case, from 1. The note is
# empty, or it gives each bad part of the text, joined by ". ".
#
# IDS is a dict of kind -> the list of known IDs. The kinds are symbol,
# linestyle, pattern, and colour (the tab names are also accepted). With
# IDS, an item ID matches with no regard to case and comes back in its
# real case. An unknown ID gives the note "No symbol NOPE" and no item.
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::route {
    namespace export parse of
    namespace ensemble create

    variable heads {symbols lines patterns colours lab inspector}
    # The keys of a route dict, in order.
    variable keys {tab item palette ground page case preset lon lat zoom note}
    # The query keys, in the order that "of" writes them.
    variable query {palette ground page case preset}
    variable palettes {day dusk night}
    variable grounds {usual LANDA DEPIT DEPVS DEPMS DEPMD DEPDW}
    variable pages {drawing grounds charts places data}
    # Tab -> the kind of its items in IDS, and the noun of the note.
    variable kinds {
        symbols {symbol symbol}
        lines {linestyle {line style}}
        patterns {pattern pattern}
        colours {colour colour}
    }
}

proc symbology::route::Empty {} {
    variable keys
    set d {}
    foreach k $keys {dict set d $k {}}
    dict set d tab symbols
    return $d
}

proc symbology::route::parse {text {ids {}}} {
    if {[catch {Parse $text $ids} d]} {
        set d [Empty]
        dict set d note "The link has a bad part: [Show $text]"
    }
    return $d
}

# A short, safe form of a text for a note.
proc symbology::route::Show {text} {
    set text [string map {\n " " \r " " \t " "} $text]
    if {[string length $text] > 60} {
        set text "[string range $text 0 59]..."
    }
    return $text
}

# The UTF-8 bytes of a text, a list of numbers. The interpreter of the web
# build has no command "encoding".
proc symbology::route::Bytes {text} {
    set out {}
    foreach c [split $text {}] {
        scan $c %c n
        if {$n < 0x80} {
            lappend out $n
        } elseif {$n < 0x800} {
            lappend out [expr {0xC0 | $n >> 6}] [expr {0x80 | $n & 0x3F}]
        } elseif {$n < 0x10000} {
            lappend out [expr {0xE0 | $n >> 12}] [expr {0x80 | $n >> 6 & 0x3F}] [expr {0x80 | $n & 0x3F}]
        } else {
            lappend out [expr {0xF0 | $n >> 18}] [expr {0x80 | $n >> 12 & 0x3F}] \
                [expr {0x80 | $n >> 6 & 0x3F}] [expr {0x80 | $n & 0x3F}]
        }
    }
    return $out
}

# The text of UTF-8 bytes. Bytes that are no UTF-8 are an error.
proc symbology::route::Chars {bytes} {
    set out {}
    set need 0
    foreach b $bytes {
        if {$need} {
            if {($b & 0xC0) != 0x80} {error "bad UTF-8"}
            set n [expr {$n << 6 | $b & 0x3F}]
            if {[incr need -1]} continue
        } elseif {$b < 0x80} {
            set n $b
        } elseif {($b & 0xE0) == 0xC0} {
            set n [expr {$b & 0x1F}]
            set need 1
            continue
        } elseif {($b & 0xF0) == 0xE0} {
            set n [expr {$b & 0x0F}]
            set need 2
            continue
        } elseif {($b & 0xF8) == 0xF0} {
            set n [expr {$b & 0x07}]
            set need 3
            continue
        } else {
            error "bad UTF-8"
        }
        append out [format %c $n]
    }
    # A long form of a character, or a part of a pair, does not come back.
    if {$need || [Bytes $out] ne $bytes} {error "bad UTF-8"}
    return $out
}

# Percent decoding of one part. A bad part is an error with the text of
# the part.
proc symbology::route::Decode {part} {
    if {![regexp {%} $part]} {return $part}
    if {[regexp {%(?![0-9A-Fa-f]{2})} $part]} {
        error "bad percent text"
    }
    # The bytes of the text in UTF-8, with each %XX as its byte.
    set out {}
    foreach {all plain hex} [regexp -all -inline {([^%]+)|%([0-9A-Fa-f]{2})} $part] {
        if {$hex ne ""} {lappend out [scan $hex %x]} else {lappend out {*}[Bytes $plain]}
    }
    return [Chars $out]
}

proc symbology::route::Encode {text} {
    set out {}
    foreach c [split $text {}] {
        if {[regexp {^[A-Za-z0-9_.~-]$} $c]} {
            append out $c
        } else {
            foreach b [Bytes $c] {append out [format %%%02X $b]}
        }
    }
    return $out
}

proc symbology::route::Parse {text ids} {
    variable heads
    variable kinds
    set d [Empty]
    set notes {}
    set text [string trim $text]
    if {[string index $text 0] eq "#"} {
        set text [string range $text 1 end]
    }
    set q {}
    set i [string first ? $text]
    if {$i >= 0} {
        set q [string range $text $i+1 end]
        set text [string range $text 0 $i-1]
    }
    set rest {}
    set i [string first / $text]
    if {$i >= 0} {
        set rest [string range $text $i+1 end]
        set head [string range $text 0 $i-1]
    } else {
        set head $text
    }
    set head [string tolower $head]
    if {$head eq "colors"} {set head colours}
    if {$head eq ""} {
        set head symbols
    } elseif {$head ni $heads} {
        lappend notes "No tab [Show $head]"
        set head symbols
        set rest {}
    }
    dict set d tab $head

    if {$rest ne ""} {
        if {$head eq "inspector"} {
            set at {}
            set i [string first @ $rest]
            if {$i >= 0} {
                set at [string range $rest $i+1 end]
                set rest [string range $rest 0 $i-1]
            }
            if {[catch {Decode $rest} item]} {
                lappend notes "The link has a bad part: [Show $rest]"
                set item {}
            }
            dict set d item $item
            if {$at ne ""} {
                set nums [split $at ,]
                set ok [expr {[llength $nums] in {2 3}}]
                foreach v $nums {
                    if {![string is double -strict $v]} {set ok 0}
                }
                if {$ok} {
                    lassign $nums lon lat zoom
                    if {abs($lon) > 180 || abs($lat) > 90} {set ok 0}
                }
                if {$ok} {
                    dict set d lon $lon
                    dict set d lat $lat
                    dict set d zoom $zoom
                } else {
                    lappend notes "The link has a bad place: [Show $at]"
                }
            }
        } elseif {[catch {Decode $rest} item]} {
            lappend notes "The link has a bad part: [Show $rest]"
        } elseif {[dict exists $kinds $head] && [dict size $ids] > 0} {
            lassign [dict get $kinds $head] kind noun
            set list {}
            if {[dict exists $ids $kind]} {
                set list [dict get $ids $kind]
            } elseif {[dict exists $ids $head]} {
                set list [dict get $ids $head]
            }
            set j [lsearch -exact -nocase $list $item]
            if {$j >= 0} {
                dict set d item [lindex $list $j]
            } else {
                lappend notes "No $noun [Show $item]"
            }
        } else {
            dict set d item $item
        }
    }

    if {$q ne ""} {
        foreach pair [split $q &] {
            if {$pair eq ""} continue
            set i [string first = $pair]
            if {$i < 0} {
                lappend notes "The link has a bad part: [Show $pair]"
                continue
            }
            set k [string range $pair 0 $i-1]
            if {[catch {Decode [string range $pair $i+1 end]} v]} {
                lappend notes "The link has a bad part: [Show $pair]"
                continue
            }
            if {[Value $k $v] eq ""} {
                lappend notes "The link has a bad part: [Show $pair]"
                continue
            }
            set v [Value $k $v]
            # The default values are the empty text, as in a link with
            # no such key.
            if {($k eq "palette" && $v eq "day") || ($k eq "ground" && $v eq "usual")
                    || ($k eq "page" && $v eq "drawing")} {
                set v {}
            }
            dict set d $k $v
        }
    }
    dict set d note [join $notes ". "]
    return $d
}

# The value of one query key in its usual form, or the empty text when the
# key or the value is not known.
proc symbology::route::Value {k v} {
    variable palettes
    variable grounds
    variable pages
    switch -- $k {
        palette {
            set v [string tolower $v]
            if {$v in $palettes} {return $v}
        }
        ground {
            set u [string toupper $v]
            if {$u in $grounds} {return $u}
            if {[string tolower $v] eq "usual"} {return usual}
        }
        page {
            set v [string tolower $v]
            if {$v in $pages} {return $v}
        }
        case {
            if {[regexp {^[0-9]{1,5}$} $v] && [scan $v %d] >= 1} {
                return [scan $v %d]
            }
        }
        preset {
            if {$v ne ""} {return $v}
        }
    }
    return {}
}

# The text of a route. DICT is a route dict or the state dict: the case of
# the state is a dict, and its index is the case of the route.
proc symbology::route::of {d} {
    variable heads
    variable query
    set tab symbols
    # The state has the view of the Inspector in one key.
    if {[dict exists $d place]} {lassign [dict get $d place] lon lat zoom; set d [dict merge $d [dict create lon $lon lat $lat zoom $zoom]]}
    if {[dict exists $d tab] && [dict get $d tab] in $heads} {
        set tab [dict get $d tab]
    }
    set text "#$tab"
    set item {}
    if {[dict exists $d item]} {set item [dict get $d item]}
    set place [expr {$tab eq "inspector" && [dict exists $d lon] && [dict get $d lon] ne ""}]
    if {$item ne "" || $place} {
        append text / [Encode $item]
    }
    # An inspector place with no chart item is "#inspector/@lon,lat".
    if {$place} {
        append text @ [dict get $d lon] , [dict get $d lat]
        if {[dict exists $d zoom] && [dict get $d zoom] ne ""} {
            append text , [dict get $d zoom]
        }
    }
    set pairs {}
    foreach k $query {
        if {![dict exists $d $k]} continue
        set v [dict get $d $k]
        if {$k eq "case" && [llength $v] > 1} {
            # The state: the index counts from 0, and the first case is
            # the default.
            if {[catch {dict get $v index} i] || ![string is integer -strict $i] || $i < 1} {
                continue
            }
            set v [expr {$i + 1}]
        }
        if {$k eq "ground" && $v eq "usual"} continue
        if {$k eq "palette" && $v eq "day"} continue
        if {$k eq "page" && $v eq "drawing"} continue
        # The state keeps the preset of the Lab in each tab.
        if {$k eq "preset" && $tab ne "lab"} continue
        if {$v eq "" || [Value $k $v] eq ""} continue
        lappend pairs $k=[Encode [Value $k $v]]
    }
    if {[llength $pairs]} {
        append text ? [join $pairs &]
    }
    return $text
}
