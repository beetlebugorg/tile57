# Depth areas: the rule DepthArea of the S-101 Portrayal Catalogue and its
# procedure SEABED01 (the conditional symbology procedure SEABED01 of the
# S-52 PresLib). Each case asks what the display shows at a position inside
# one depth area of the sample cell US5MD1MC.

# A position in the depth area DRVAL1 3.6, DRVAL2 5.4.
set ::at_3_6 {-76.460719 38.965977}
# A position in the depth area DRVAL1 0, DRVAL2 1.8.
set ::at_0 {-76.460359 38.946319}

spec S-101PC DepthArea "The fill of a depth area is in viewing group 13030 at drawing priority 3" \
    -source "S-101 PC Rules/DepthArea.lua" \
    -setup { cell US5MD1MC.000 } {
    set fills [pick [display -at $::at_3_6 -scale 12000] kind fill class DEPARE]
    assert {[llength $fills] == 1} "fills: $fills"
    set f [lindex $fills 0]
    assert {[dict get $f viewingGroup] eq "13030"} $f
    assert {[dict get $f priority] eq "3"} $f
}

spec S-101PC SEABED01 "Four shades: a depth range between the shallow and the safety contour fills with DEPMS" \
    -source "S-101 PC Rules/SEABED01.lua" \
    -setup {
        cell US5MD1MC.000
        mariner {FourShades true ShallowContour 2 SafetyContour 10 DeepContour 30}
    } {
    assert {[shows [display -at $::at_3_6 -scale 12000] kind fill color DEPMS class DEPARE]}
}

spec S-101PC SEABED01 "Four shades: a depth range from the safety contour fills with DEPMD" \
    -source "S-101 PC Rules/SEABED01.lua" \
    -setup {
        cell US5MD1MC.000
        mariner {FourShades true ShallowContour 2 SafetyContour 3 DeepContour 30}
    } {
    assert {[shows [display -at $::at_3_6 -scale 12000] kind fill color DEPMD class DEPARE]}
}

spec S-101PC SEABED01 "Two shades: a depth range from the safety contour fills with DEPDW" \
    -source "S-101 PC Rules/SEABED01.lua" \
    -setup {
        cell US5MD1MC.000
        mariner {FourShades false SafetyContour 3}
    } {
    assert {[shows [display -at $::at_3_6 -scale 12000] kind fill color DEPDW class DEPARE]}
}

spec S-101PC SEABED01 "Two shades: a depth range that starts at 0 m fills with DEPVS" \
    -source "S-101 PC Rules/SEABED01.lua" \
    -setup {
        cell US5MD1MC.000
        mariner {FourShades false SafetyContour 10}
    } {
    assert {[shows [display -at $::at_0 -scale 12000] kind fill color DEPVS class DEPARE]}
}

spec S-52 10.5.7 "A shallow depth area has the pattern DIAMOND1 in viewing group 90000" \
    -source "S-101 PC Rules/SEABED01.lua" \
    -setup {
        cell US5MD1MC.000
        mariner {FourShades true ShallowContour 2 SafetyContour 10 DeepContour 30}
    } {
    set p [pick [display -at $::at_0 -scale 12000] kind pattern id DIAMOND1]
    assert {[llength $p] == 1} "patterns: $p"
    assert {[dict get [lindex $p 0] viewingGroup] eq "90000"}
    assert {[dict get [lindex $p 0] priority] eq "9"}
}

spec S-52 10.5.7 "A depth area deeper than the safety contour has no pattern DIAMOND1" \
    -source "S-101 PC Rules/SEABED01.lua" \
    -setup {
        cell US5MD1MC.000
        mariner {FourShades true ShallowContour 2 SafetyContour 3 DeepContour 30}
    } {
    assert {![shows [display -at $::at_3_6 -scale 12000] kind pattern id DIAMOND1]}
}

# The same fact by feature ID, for the engines that keep the IDs.
spec S-101PC SEABED01 "By ID: each depth area from 0 m fills with DEPVS in two shades" \
    -requires ids -source "S-101 PC Rules/SEABED01.lua" \
    -setup {
        cell US5MD1MC.000
        mariner {FourShades false SafetyContour 10}
    } {
    set ids [features -class DEPARE -where {DRVAL1 0}]
    assert {[llength $ids] > 0}
    foreach id $ids {
        assert {[instr [portray $id] ColorFill] eq "DEPVS"} "feature $id"
    }
}
