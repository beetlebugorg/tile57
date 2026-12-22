# The commands that the page of the web build calls (web/symbology.mjs).
#
#   symbology::web::go TEXT      ;# shows the route TEXT, such as #symbols/BOYCAN11
#   symbology::web::scheme       ;# the page changed the light or dark scheme
#   symbology::web::arrived REL  ;# a data file is here, after `app::read` of it
#
# The desktop host does not run this file.

namespace eval symbology::web {}

# The page calls it at a change of the hash: a link, or the back button.
proc symbology::web::go {text} {
    set ids {}
    foreach kind {symbol linestyle pattern} {
        dict set ids $kind [lmap d [engine::list $kind] {dict get $d id}]
    }
    dict set ids colour [lmap d [engine::list color] {dict get $d id}]
    set r [symbology::route parse $text $ids]
    symbology::state::set tab [dict get $r tab]
    symbology::state::set item [dict get $r item]
    foreach {key default} {palette day ground usual} {
        set v [dict get $r $key]
        symbology::state::set $key [expr {$v eq "" ? $default : $v}]
    }
    if {[dict get $r note] ne ""} {symbology::state::set status [dict get $r note]}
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
