# The state of the symbology app: one dict, read by the views and the
# tests, and changed only through symbology::state::set.
#
#   symbology::state             ;# the whole dict
#   symbology::state::get KEY    ;# one value
#   symbology::state::set KEY V  ;# change one value, then call the listeners
#   symbology::state::on KEY CMD ;# call CMD KEY VALUE after each change
#   symbology::state::off KEY CMD
#   symbology::state::item TAB   ;# the selected item of one tab
#   symbology::state::reset      ;# the first state, with no listeners
#
# Each tab keeps its own selected item. The key "item" is the item of the
# current tab: a set of "tab" also changes "item" to the item of the new
# tab, and a set of "item" changes the item of the current tab.
#
# A set to a value equal to the old value calls no listener. A listener
# that fails does not stop the next listeners: its message goes on the
# list symbology::errors.
#
# The key "place" is the view of the Inspector: {LON LAT ZOOM}, or "".
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology {
    variable errors {}
    namespace eval state {
        # The keys of the state, in order.
        variable keys {tab item preset palette ground page scheme divider focus route
            editor mariner case place status}
        variable data {}
        # Tab name -> the selected item of that tab.
        variable picks {}
        # Key -> the list of listener commands.
        variable listeners {}
    }
}

# The first value of each key.
proc symbology::state::initial {} {
    return [dict create \
        tab symbols \
        item {} \
        preset {} \
        palette day \
        ground usual \
        page drawing \
        scheme light \
        divider 62 \
        focus {} \
        route {} \
        editor {class {} attrs {}} \
        mariner {} \
        case {chart {} index 0 marker 1 zoom 0} \
        place {} \
        status {}]
}

proc symbology::state::reset {} {
    variable data
    variable picks
    variable listeners
    ::set data [initial]
    ::set picks {}
    ::set listeners {}
    ::set ::symbology::errors {}
}

proc symbology::state {} {
    return $state::data
}

proc symbology::state::get {key} {
    variable data
    if {![dict exists $data $key]} {
        error "no state key \"$key\""
    }
    return [dict get $data $key]
}

proc symbology::state::item {tab} {
    variable picks
    if {[dict exists $picks $tab]} {
        return [dict get $picks $tab]
    }
    return {}
}

proc symbology::state::set {key value} {
    variable data
    variable picks
    if {![dict exists $data $key]} {
        error "no state key \"$key\""
    }
    if {[Same [dict get $data $key] $value]} {
        return $value
    }
    ::set changed [list $key]
    dict set data $key $value
    if {$key eq "tab"} {
        ::set item [item $value]
        if {[dict get $data item] ne $item} {
            dict set data item $item
            lappend changed item
        }
    } elseif {$key eq "item"} {
        dict set picks [dict get $data tab] $value
    }
    Notify $changed
    return $value
}

# Two values are equal when their text is equal. Two dicts are equal when
# they have the same keys with equal values, in any order.
proc symbology::state::Same {a b} {
    if {$a eq $b} {return 1}
    if {[catch {dict size $a} na] || [catch {dict size $b} nb]} {return 0}
    if {$na != $nb || $na == 0} {return 0}
    foreach {k v} $a {
        if {![dict exists $b $k] || ![Same $v [dict get $b $k]]} {return 0}
    }
    return 1
}

proc symbology::state::Notify {changed} {
    variable data
    variable listeners
    foreach key $changed {
        if {![dict exists $listeners $key]} continue
        ::set v [dict get $data $key]
        foreach cmd [dict get $listeners $key] {
            if {[catch {uplevel #0 [linsert $cmd end $key $v]} msg]} {
                lappend ::symbology::errors "listener of $key: $msg"
            }
        }
    }
}

proc symbology::state::on {key cmd} {
    variable data
    variable listeners
    if {![dict exists $data $key]} {
        error "no state key \"$key\""
    }
    dict lappend listeners $key $cmd
    return $cmd
}

proc symbology::state::off {key cmd} {
    variable listeners
    if {![dict exists $listeners $key]} return
    ::set list [dict get $listeners $key]
    ::set i [lsearch -exact $list $cmd]
    if {$i >= 0} {
        dict set listeners $key [lreplace $list $i $i]
    }
    return
}

symbology::state::reset
