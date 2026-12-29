# The commands that the page of the web build calls (web/symbology.mjs).
#
#   symbology::web::go TEXT      ;# shows the route TEXT, such as #symbols/BOYCAN11
#   symbology::web::scheme       ;# the page changed the light or dark scheme
#   symbology::web::arrived REL  ;# a data file is here, after `app::read` of it
#   symbology::web::picked REL   ;# the user chose a chart file: `app::read` has it
#
# The page sets symbology::web::address, its URL with no hash, for the
# command "Copy link".
#
# The desktop host does not run this file.

namespace eval symbology::web {}

# The variable of a file that arrived is in it. The commands `app::` of the host make no
# namespace, so a page with no wait before had none.
namespace eval ::app {}

# The page calls it at a change of the hash: a link, or the back button.
proc symbology::web::go {text} {
    symbology::history::open $text
}

# ztk sends <<SchemeChanged>> for a change of the system and of
# `ztk::style scheme`. A change of the page has no event of its own.
proc symbology::web::scheme {} {
    event generate . <<SchemeChanged>>
}

# `app::read` waits for the variable. A read that could not wait gave the
# error code TILE57 PENDING: its page reads again at the event.
proc symbology::web::arrived {rel} {
    set ::app::arrived $rel
    event generate . <<SymbologyFile>> -data $rel -when tail
}

proc symbology::web::picked {rel} {
    set name [lindex [split $rel /] end]
    if {[catch {app::read $rel} bytes]} {
        symbology::inspector::Refuse $bytes
    } elseif {![string match PMTiles* $bytes] && ![regexp {^[0-9]{5}.L} [string range $bytes 0 6]]} {
        symbology::inspector::Refuse "\"$name\" is not a chart: a chart is a .000 or a .pmtiles file"
    } else {
        symbology::inspector::add $name $bytes
    }
}
