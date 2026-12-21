# The tests of app/theme.tcl.

test theme-order-27 {
    set n 0
    foreach parent {light dark other} {
        foreach stored {light dark other} {
            foreach system {light dark other} {
                if {$parent ne "other"} {
                    set want $parent
                } elseif {$stored ne "other"} {
                    set want $stored
                } elseif {$system ne "other"} {
                    set want $system
                } else {
                    set want light
                }
                set got [symbology::theme resolve [dict create parent $parent stored $stored system $system]]
                equal $got $want "parent $parent, stored $stored, system $system"
                incr n
            }
        }
    }
    equal $n 27
}

test theme-auto-falls-through {
    equal [symbology::theme resolve {parent {} stored auto system dark}] dark
}

test theme-missing-keys {
    equal [symbology::theme resolve {}] light
    equal [symbology::theme resolve {system dark}] dark
    equal [symbology::theme resolve {stored dark}] dark
}

test theme-case-and-space {
    equal [symbology::theme resolve {parent { Dark }}] dark
}

test theme-contrast-ends {
    equal [format %.1f [symbology::theme contrast #000000 #ffffff]] 21.0
    equal [format %.1f [symbology::theme contrast #ffffff #000000]] 21.0
    equal [format %.1f [symbology::theme contrast #777777 #777777]] 1.0
}

test theme-contrast-forms {
    set a [symbology::theme contrast #1f3a6e #f8f4ea]
    set b [symbology::theme contrast 1f3a6e {248 244 234}]
    equal [format %.4f $a] [format %.4f $b]
}

test theme-contrast-known {
    # The WCAG example: #767676 on white is 4.54:1.
    equal [format %.2f [symbology::theme contrast #767676 #ffffff]] 4.54
}

test theme-contrast-bad {
    check {[catch {symbology::theme contrast #12 #ffffff}]}
}

test theme-colors-keys {
    foreach s {light dark} {
        set d [symbology::theme colors $s]
        foreach k {--bg --fg --muted --accent --accent-fg --accent-hover --border --field-bg --radius --shadow
            --surface --line-strong --accent-soft --warn --warn-soft} {
            check {[dict exists $d $k]} "$s has $k"
        }
    }
    equal [dict get [symbology::theme colors light] --bg] #f8f4ea
    equal [dict get [symbology::theme colors dark] --bg] #1a1915
    equal [dict get [symbology::theme colors dark] --shadow] none
    check {[catch {symbology::theme colors dusk}]}
}

test theme-text-pairs-4.5 {
    set bad {}
    foreach s {light dark} {
        set c [symbology::theme colors $s]
        foreach {fg bg} {--fg --bg --muted --bg --accent-fg --accent --fg --field-bg} {
            set r [symbology::theme contrast [dict get $c $fg] [dict get $c $bg]]
            if {$r < 4.5} {lappend bad "$s $fg on $bg [format %.2f $r]"}
        }
    }
    equal $bad {} "pairs under 4.5:1"
}
