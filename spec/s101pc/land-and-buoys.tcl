# Land areas and lateral buoys of the sample cell US5MD1MC.

spec S-101PC LandArea "A land area fills with LANDA in viewing group 12010 at drawing priority 3" \
    -source "S-101 PC Rules/LandArea.lua" \
    -setup { cell US5MD1MC.000 } {
    set f [pick [display -at {-76.464642 38.948052} -scale 12000] kind fill class LNDARE]
    assert {[llength $f] == 1} "fills: $f"
    assert {"LANDA" in [dict get [lindex $f 0] color]}
    assert {[dict get [lindex $f 0] viewingGroup] eq "12010"}
    assert {[dict get [lindex $f 0] priority] eq "3"}
}

# Lake Ogleton Buoy 7: BOYSHP 2 (can), COLOUR 4 (green), SCAMIN 29999.
set ::buoy7 {-76.4725278 38.9471111}

spec S-101PC LateralBuoy "Paper chart symbols: a green can buoy shows BOYCAN11 in viewing group 27010" \
    -source "S-101 PC Rules/LateralBuoy.lua" \
    -setup {
        cell US5MD1MC.000
        mariner {SimplifiedSymbols false}
    } {
    # Buoy 6 is near, so the display can show its symbol too.
    set s [pick [display -at $::buoy7 -scale 12000] kind symbol class BOYLAT id BOYCAN11]
    assert {[llength $s] == 1} "symbols: $s"
    assert {[dict get [lindex $s 0] viewingGroup] eq "27010"}
    assert {[dict get [lindex $s 0] priority] eq "24"}
}

spec S-101PC LateralBuoy "Simplified symbols: a green can buoy shows BOYLAT23" \
    -source "S-101 PC Rules/LateralBuoy.lua" \
    -setup {
        cell US5MD1MC.000
        mariner {SimplifiedSymbols true}
    } {
    assert {[shows [display -at $::buoy7 -scale 12000] kind symbol id BOYLAT23 class BOYLAT]}
}

spec S-101PC LateralBuoy "The data keeps the class and the attributes of a buoy" \
    -level data -source "S-57 Appendix A, object class BOYLAT" \
    -setup { cell US5MD1MC.000 } {
    set b {}
    foreach f [pick [data -at $::buoy7 -scale 12000] class BOYLAT] {
        if {[dict get $f attrs OBJNAM] eq "Lake Ogleton Buoy 7"} { lappend b $f }
    }
    assert {[llength $b] == 1} "features: $b"
    assert {[dict get [lindex $b 0] prim] eq "point"}
    set attrs [dict get [lindex $b 0] attrs]
    assert {[dict get $attrs BOYSHP] eq "2"}
    assert {[dict get $attrs COLOUR] eq "4"}
    assert {[dict get $attrs OBJNAM] eq "Lake Ogleton Buoy 7"}
}
