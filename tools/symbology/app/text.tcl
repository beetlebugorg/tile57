# The display text of the symbology app.
#
#   symbology::text describe TEXT  ;# a description, with a space after each comma
#   symbology::text variant NAME   ;# the variant of a real chart case, in words
#
# The descriptions come from the IHO catalogue. The app shows them with one
# change: a comma with no space after it gets one space. The data stays as
# it is.
#
# The variants are the names of index.json of the real chart cases. The
# variant "base" has no words. An unknown variant comes back as it is.
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::text {
    namespace export describe variant
    namespace ensemble create

    variable variants {
        base {}
        simplified {simplified symbols}
        plain {plain boundaries}
        full {full light lines}
        lights {full light lines}
    }
}

proc symbology::text::describe {text} {
    regsub -all {,(?=[^\s])} $text {, } text
    return $text
}

proc symbology::text::variant {name} {
    variable variants
    if {[dict exists $variants $name]} {
        return [dict get $variants $name]
    }
    return $name
}
