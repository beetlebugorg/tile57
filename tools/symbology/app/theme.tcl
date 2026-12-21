# The light and dark theme of the symbology app.
#
#   symbology::theme resolve DICT      ;# light or dark
#   symbology::theme contrast C1 C2    ;# the contrast ratio, 1.0 to 21.0
#   symbology::theme colors light|dark ;# the colour variables, a dict
#
# The theme follows the docs site. The keys of DICT are parent (the
# data-theme attribute of the parent page), stored (the value of the
# localStorage key "beetlebug-theme"), and system (the value of
# prefers-color-scheme). The first of these that is "light" or "dark" is
# the theme. Any other value, such as "auto", goes to the next key. With
# no such value, the theme is light.
#
# A colour is "#rrggbb", "rrggbb", or a list of three numbers 0-255.
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::theme {
    namespace export resolve contrast colors luminance
    namespace ensemble create

    # The variables of the modern ztk theme and of the app sheet, set to
    # the colours of the docs site.
    variable table {
        --bg {#f8f4ea #1a1915}
        --fg {#2a2721 #e4ddcd}
        --muted {#5c574d #9d9687}
        --accent {#1f3a6e #a9c1ee}
        --accent-fg {#f8f4ea #14161b}
        --accent-hover {#152a52 #c9d8f5}
        --border {#e2dacb #332f28}
        --field-bg {#fbf8f1 #1f1d18}
        --radius {6px 6px}
        --shadow {{rgba(42,39,33,.12)} none}
        --surface {#fbf8f1 #1f1d18}
        --line-strong {#cbc1ac #555046}
        --accent-soft {#e2e6ee #232d40}
        --warn {#8a4600 #f0b867}
        --warn-soft {#f6e6c8 #2e2617}
    }
}

proc symbology::theme::resolve {d} {
    foreach key {parent stored system} {
        if {[dict exists $d $key]} {
            set v [string tolower [string trim [dict get $d $key]]]
            if {$v in {light dark}} {return $v}
        }
    }
    return light
}

proc symbology::theme::colors {scheme} {
    variable table
    switch -- $scheme {
        light {set i 0}
        dark {set i 1}
        default {error "bad scheme \"$scheme\": should be light or dark"}
    }
    set d {}
    dict for {k v} $table {
        dict set d $k [lindex $v $i]
    }
    return $d
}

# The three channels of a colour, 0-255.
proc symbology::theme::Rgb {c} {
    if {[llength $c] == 3} {
        foreach v $c {
            if {![string is double -strict $v]} {
                error "bad colour \"$c\""
            }
        }
        return $c
    }
    set c [string trimleft $c #]
    if {![regexp {^[0-9A-Fa-f]{6}$} $c]} {
        error "bad colour \"$c\""
    }
    scan $c %2x%2x%2x r g b
    return [list $r $g $b]
}

# The relative luminance of a colour in the sRGB space, 0.0 to 1.0.
proc symbology::theme::luminance {c} {
    set l {}
    foreach v [Rgb $c] {
        set v [expr {$v / 255.0}]
        if {$v <= 0.04045} {
            lappend l [expr {$v / 12.92}]
        } else {
            lappend l [expr {pow(($v + 0.055) / 1.055, 2.4)}]
        }
    }
    lassign $l r g b
    return [expr {0.2126 * $r + 0.7152 * $g + 0.0722 * $b}]
}

proc symbology::theme::contrast {c1 c2} {
    set a [luminance $c1]
    set b [luminance $c2]
    if {$a < $b} {lassign [list $a $b] b a}
    return [expr {($a + 0.05) / ($b + 0.05)}]
}
