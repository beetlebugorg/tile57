# The words of the feature editor: the plain labels, the questions of each
# class, the ready examples, and the sentences below the picture.
#
#   symbology::labwords::examples            ;# {PRESET {NAME SPAN} ...}: the first choice in the list
#   symbology::labwords::questions CLASS     ;# the acronyms that show first, or {}
#   symbology::labwords::common ACR          ;# 1 for an attribute that each class has
#   symbology::labwords::label ACR NAME      ;# "Flash pattern"; NAME with no entry
#   symbology::labwords::hint ACR            ;# one short line of help, or ""
#   symbology::labwords::value ACR CODE NAME ;# the text of a code: "Red · 3"
#   symbology::labwords::code TEXT           ;# the code of such a text, else TEXT
#   symbology::labwords::part CLASS NAME ATTRS COLOURS ;# "Green light", "Water, 2 to 10 m"
#   symbology::labwords::said LABEL WAS NOW EFFECT TEXT ;# what an edit did, in one or two sentences
#   symbology::labwords::light ATTRS COLOURS KIND ;# the meaning of the text of a light
#
# S-57 gives each attribute a name for a chart maker, such as "Sector limit
# 1". The labels here are for a person at sea or a developer who sees the
# acronym for the first time. The form shows the acronym in small type after
# the label, and the tooltip has the name of S-57.
#
# The questions of a class are the attributes that change its picture in
# most presets. A class with no entry shows the attributes that the rules
# read (lab.tcl).
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::labwords {
    # Preset -> its short name, and the chart px that its small picture shows
    # across, for the zoom 14.
    variable examples {
        light-sectors {{Light with colored sectors} 150}
        light-all-around {{Light seen all around} 60}
        buoy-lateral-port-b {{Green can buoy} 60}
        buoy-lateral-starboard-b {{Red nun buoy} 50}
        buoy-cardinal-north {{North cardinal buoy} 70}
        buoy-safe-water {{Safe water buoy} 70}
        wreck-dangerous {{Dangerous wreck} 60}
        rock-awash {{Rock awash} 50}
        restricted-no-anchor {{No-anchoring area} 180}
        landmark-church {{Church} 50}
    }

    # Classes -> the acronyms that show first.
    variable asks {
        LIGHTS {COLOUR SECTR1 SECTR2 LITCHR SIGGRP SIGPER HEIGHT VALNMR}
        {BOYLAT BOYISD BOYSAW BOYSPP BOYINB} {BOYSHP COLOUR OBJNAM}
        BOYCAR {BOYSHP CATCAM COLOUR OBJNAM}
        {BCNLAT BCNISD BCNSAW BCNSPP} {BCNSHP COLOUR OBJNAM}
        BCNCAR {BCNSHP CATCAM COLOUR OBJNAM}
        {TOPMAR DAYMAR} {TOPSHP COLOUR}
        WRECKS {CATWRK VALSOU WATLEV QUASOU OBJNAM}
        OBSTRN {CATOBS VALSOU WATLEV OBJNAM}
        UWTROC {WATLEV VALSOU OBJNAM}
        LNDMRK {CATLMK CONVIS FUNCTN OBJNAM}
        RESARE {RESTRN CATREA}
        ACHARE {RESTRN OBJNAM CATACH}
        {DEPARE DRGARE} {DRVAL1 DRVAL2}
        DEPCNT {VALDCO}
        FAIRWY {ORIENT TRAFIC OBJNAM}
        BRIDGE {CATBRG VERCLR HORCLR OBJNAM}
        SBDARE {NATSUR NATQUA WATLEV}
    }
    # The attributes that each class has. Most of them only add the symbol
    # of a note, so they do not show first in a class with no entry above.
    variable common {INFORM NINFOM NOBJNM TXTDSC NTXTDS PICREP SCAMIN SCAMAX STATUS SORDAT SORIND}

    # Acronym -> {LABEL HINT}.
    variable words {
        BCNSHP {Shape {}}
        BOYSHP {Shape {}}
        CATACH {{Kind of anchorage} {}}
        CATBRG {{Kind of bridge} {}}
        CATCAM {{Side of the danger} {A north mark is north of the danger. Pass on its north side.}}
        CATLAM {{Side of the channel} {}}
        CATLIT {{Kind of light} {}}
        CATLMK {{What it is} {}}
        CATOBS {{What it is} {}}
        CATREA {{Kind of area} {}}
        CATWRK {{Kind of wreck} {}}
        COLOUR {Color {}}
        COLPAT {{Color pattern} {}}
        CONRAD {{Seen on radar} {}}
        CONVIS {{Easy to see from the water} {}}
        DRVAL1 {{Shallowest depth} {}}
        DRVAL2 {{Deepest depth} {}}
        FUNCTN {{Used as} {}}
        HEIGHT {Height {}}
        HORCLR {{Free width} {}}
        LITCHR {{Flash pattern} {}}
        NATQUA {{Kind of surface} {}}
        NATSUR {{Bottom} {}}
        OBJNAM {Name {}}
        ORIENT {Direction {}}
        QUASOU {{How sure is the depth} {}}
        RESTRN {{Not allowed here} {}}
        SECTR1 {{Shows from} {The bearing of the light from the boat.}}
        SECTR2 {{Shows to} {}}
        SIGGRP {{Flashes in a group} {(2) is two flashes, then dark.}}
        SIGPER {{Repeats every} {}}
        TOPSHP {Shape {}}
        TRAFIC {{Way of the traffic} {}}
        VALDCO {{Depth of the line} {}}
        VALNMR {{Seen from up to} {In nautical miles, M on a chart.}}
        VALSOU {{Depth over it} {}}
        VERCLR {{Free height below it} {}}
        WATLEV {{Above or below the water} {}}
        SCAMIN {{Hidden at small scale} {}}
        INFORM {{Note} {}}
        NINFOM {{Note in the national language} {}}
        NOBJNM {{Name in the national language} {}}
        TXTDSC {{File with a text} {}}
        NTXTDS {{File with a text in the national language} {}}
        PICREP {{File with a picture} {}}
        MARSYS {{Buoyage system} {}}
    }

    # Acronym -> CODE -> the text, where the name of S-57 needs a word of
    # help.
    variable values {
        LITCHR {
            1 {Always on (fixed)} 2 {Short flashes (flashing)} 3 {Long flashes}
            4 {Quick flashes} 5 {Very quick flashes} 6 {Ultra quick flashes}
            7 {On and off, equal times (isophase)} 8 {On, with short dark gaps (occulting)}
            12 {A letter in Morse code}
        }
        BOYSHP {1 {Cone (nun)} 2 {Can} 3 {Ball} 4 {Pillar} 5 {Spar} 6 {Barrel} 7 {Super-buoy}}
        CATCAM {1 North 2 East 3 South 4 West}
        CATLAM {
            1 {Port side} 2 {Starboard side}
            3 {Main channel to starboard} 4 {Main channel to port}
        }
        CONVIS {1 Yes 2 No}
    }

    # The code of LITCHR -> its part of the meaning of a light text.
    variable patterns {
        1 {always on} 2 {short flashes} 3 {long flashes} 4 {quick flashes}
        5 {very quick flashes} 6 {ultra quick flashes} 7 {on and off for equal times}
        8 {on, with short dark gaps} 12 {a letter in Morse code}
    }
    variable dot " \u00b7 "
}

proc symbology::labwords::examples {} {
    variable examples
    return $examples
}

proc symbology::labwords::questions {class} {
    variable asks
    dict for {classes list} $asks {
        if {$class in $classes} {return $list}
    }
    return {}
}

proc symbology::labwords::common {acronym} {
    variable common
    expr {$acronym in $common}
}

proc symbology::labwords::label {acronym name} {
    variable words
    if {[dict exists $words $acronym]} {return [lindex [dict get $words $acronym] 0]}
    return $name
}

proc symbology::labwords::hint {acronym} {
    variable words
    if {[dict exists $words $acronym]} {return [lindex [dict get $words $acronym] 1]}
    return {}
}

# The plain name of a code, with a capital letter.
proc symbology::labwords::name {acronym code name} {
    variable values
    if {[dict exists $values $acronym $code]} {return [dict get $values $acronym $code]}
    return [string toupper $name 0 0]
}

proc symbology::labwords::value {acronym code name} {
    variable dot
    return [name $acronym $code $name]$dot$code
}

proc symbology::labwords::code {text} {
    variable dot
    # A value of a list can have the mark of the same picture.
    regsub { \(same picture\)$} $text {} text
    set i [string last $dot $text]
    if {$i >= 0} {
        set code [string range $text [expr {$i + [string length $dot]}] end]
        if {[string is digit -strict $code]} {return $code}
    }
    return $text
}

proc symbology::labwords::part {class name attrs colours} {
    if {$class eq "LIGHTS"} {
        if {![llength $colours]} {return Light}
        return "[string toupper [string tolower [join $colours { and }]] 0 0] light"
    }
    if {$class in {DEPARE DRGARE} && [dict exists $attrs DRVAL1]} {
        set text "Water, [dict get $attrs DRVAL1]"
        if {[dict exists $attrs DRVAL2]} {append text " to [dict get $attrs DRVAL2]"}
        return "$text m"
    }
    # "Buoy, lateral" is the name for a list in the order of the alphabet.
    return [lindex [split $name ,] 0]
}

# EFFECT is same, text, hidden, notext, symbol, drawing, or "". TEXT is the new text on the chart.
proc symbology::labwords::said {label was now effect text} {
    if {$was eq $now} return
    if {$now eq ""} {
        set out "$label is empty now."
    } elseif {$was eq ""} {
        set out "$label is now $now."
    } else {
        set out "$label: $was is now $now."
    }
    switch -- $effect {
        same {append out " The picture stays the same."}
        text {append out " The text on the chart is now \"$text\"."}
        hidden {append out " The rules give the text \"$text\", but the picture has no space for it."}
        notext {append out " The text on the chart is gone."}
        symbol {append out " The symbol changed."}
        drawing {append out " The picture changed."}
    }
    return $out
}

# The meaning of the text of a light, such as "Oc G 6s18m8M", from the
# attributes that the rules make it from. KIND is the name of LITCHR.
proc symbology::labwords::light {attrs colours kind} {
    variable patterns
    set list {}
    if {[llength $colours]} {lappend list [string tolower [join $colours { and }]]}
    set code [expr {[dict exists $attrs LITCHR] ? [dict get $attrs LITCHR] : ""}]
    if {[dict exists $patterns $code]} {
        lappend list [dict get $patterns $code]
    } elseif {$code ne ""} {
        lappend list [string tolower $kind]
    }
    if {[dict exists $attrs SIGGRP] && [regexp {^\(([0-9]+)\)$} [dict get $attrs SIGGRP] -> n] && $n > 1} {
        lappend list "$n at a time"
    }
    foreach {a before after} {SIGPER {every } { s} HEIGHT {} { m high} VALNMR {seen from } { miles}} {
        if {[dict exists $attrs $a]} {lappend list $before[dict get $attrs $a]$after}
    }
    return [join $list {, }]
}
