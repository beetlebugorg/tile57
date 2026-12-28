#!/bin/sh
# The pictures of the conformance page: the same place on a real NOAA
# chart, drawn by tile57 as it is and by tile57 with a fix. The file is a
# Tcl script that starts as a shell script. It needs tclsh 8.6 and cwebp. \
exec tclsh "$0" "$@"
#
# Copyright (c) 2026 Jeremy Collins. SPDX-License-Identifier: MIT
#
#   scripts/conformance-pictures.tcl -enc ENC_ROOT -before PROGRAM
#       -after PROGRAM ?-contour PROGRAM? ?-only ID? ?-out DIR?
#       ?-keep DIR?
#
# ENC_ROOT is a folder with the charts as CELL/CELL.000, the form of the
# zip files of https://charts.noaa.gov/ENCs/. Each chart is public domain.
# Use no other chart here. A chart that is missing stops the script, and
# the message gives the address of its zip file.
#
# The programs are builds of tile57. -before is the commit in `now` below.
# -after has the fixes in one build. -contour is a build of the branch
# fix-danger-contour, which does not go together with the others yet. When
# all fixes are on main, one program is enough: change `fixed`, and give the
# program as -after and as -contour. With no -before, the left pictures
# stay as they are, and the program of -after draws the successes.
#
# The script writes img/ID-now.webp and img/ID-fixed.webp, and
# failures.json, into docs/static/conformance (or DIR). A picture is the
# output of tile57 with no change: the script does not draw on it. A ring
# is data for the page. It also writes img/ID-good.webp and successes.json,
# the places where the program of -before draws what the rule asks. -only
# makes the pictures of one cause or of one success again, and still writes
# the two JSON files. -keep has the PNG files. After it, run
# `tclsh tools/spec-page.tcl page docs/static/conformance`.
#
# A success is a real place that shows the same rule as some checks. It is
# never the test itself, and the page says so.
#
# `reasons` of a cause are texts of tools/conformance/notes.json without the start "Fault of
# tile57: " (or the start of `other`). The page finds the failed checks of
# a cause by these texts, so each reason of a failed check is in one cause.
# The script stops when a reason is not in notes.json, or is in no cause.

set root [file dirname [file dirname [file normalize [info script]]]]
set now 3245c57
set fixed "The fixes of this part are written, and they are not on the main branch yet."
set normal {960 720}

proc die {msg} {puts stderr "conformance-pictures: $msg"; exit 1}

array set opt [list -enc "" -before "" -after "" -contour "" -only "" -keep "" -out [file join $root docs static conformance]]
foreach {k v} $argv {
    if {![info exists opt($k)] || $v eq ""} {die "bad option $k (see the top of the script)"}
    set opt($k) $v
}

# ---- JSON -----------------------------------------------------------------

proc jstr {s} {return "\"[string map {\\ \\\\ \" \\\" \n \\n} $s]\""}
proc jlist {items} {return "\[[join $items {, }]\]"}
proc jobj {pairs {pad ""}} {
    set out {}
    foreach {k v} $pairs {lappend out "$pad  [jstr $k]: $v"}
    return "{\n[join $out ",\n"]\n$pad}"
}
# The values of a flat JSON object of strings, which notes.json is.
proc noteTexts {file} {
    set f [open $file]; fconfigure $f -encoding utf-8; set s [read $f]; close $f
    set texts {}
    foreach line [split $s \n] {
        if {[regexp {^\s*"(?:[^"\\]|\\.)*":\s*"((?:[^"\\]|\\.)*)",?\s*$} $line -> t]} {
            dict set texts [string map {\\\" \" \\\\ \\} $t] 1
        }
    }
    return [dict keys $texts]
}

# ---- the causes -----------------------------------------------------------

set groups {}
# group TITLE: the causes after it are in this group of the page.
proc group {title} {lappend ::groups $title {}}
# cause ID BODY: one cause with a picture. The keys of BODY:
#   title risk look  the texts of the page
#   reasons          the reasons in notes.json, or
#   found            how the fault was found, when no check has it
#   chart scale place  the NOAA chart, its scale 1:N, and the place
#   view size        lon,lat,zoom and the size of the picture in px
#   flags setting    the options of `tile57 png` and the same in words
#   bake             1 = bake the chart first, and draw the baked library
#   with             the program of the right picture: after or contour
#   rings            {lon lat width ?dx dy?}: a place on the chart, and the
#                    width and the shift of its ring in percent of the picture
#   rule fix         the clause and the state of the fix
#   now fixed        the text of each picture for a reader who cannot see it
#   done             the commits of the fix, when it is on the main branch:
#                    the page shows the cause as fixed
proc cause {id body} {
    set c [dict merge {reasons {} done {} found {} bake 0 with after flags {} setting "The start values of the program." rings {}} $body]
    dict set c id $id
    set ::groups [lreplace $::groups end end [concat [lindex $::groups end] [list $c]]]
}
set bare {}
proc bare {id title reasons why} {lappend ::bare [list $id $title $reasons $why]}
set other {}
proc other {id title reasons why} {lappend ::other [list $id $title $reasons $why]}

set seaman {--safety 10 --safety-depth 10 --shallow 5 --deep 20}
set pending "Written, and not on the main branch yet."

group "Shallow water and dangers"

cause hole [dict create \
    title "A shoal has the color of deeper water" \
    risk "The mariner sees one even depth where the chart has a shoal, and can steer over it." \
    look "The dark blue shoal in the right picture. In the left picture its north part is gone, and the rest ends in a straight line at the edge of a tile." \
    found "No check has it. A comparison of finished pictures found it on 2026-12-22, and the known limitations list it." \
    chart US4MA1EE scale 45000 place "Horseshoe Shoal, Nantucket Sound, Massachusetts" \
    view -70.3637,41.524,13 flags {--no-other --safety 10 --shallow 5} \
    setting "Safety contour 10 m, shallow contour 5 m, display category Standard. With some other settings the shoal shows." \
    rule "S-52 PresLib 13.2.1: the color of a depth area comes from its own depth." done {0595f0dc 85939d96} fix "On the main branch." \
    now "Light blue water over all of Horseshoe Shoal, with a small dark strip that has a straight upper edge." \
    fixed "The full shoal in dark blue, from the green buoy in the north to the red buoy in the south."]

cause missing [dict create \
    title "A rock in safe water is not on the display" \
    risk "The mariner sees safe water where the chart has a rock near the surface." \
    look "The two magenta symbols with a cross. The left picture does not have them." \
    found "No check has it. A comparison of finished pictures found it on 2026-12-22, and the known limitations list it." \
    chart US5MA1DH scale 12000 place "Nashawena Island, Massachusetts" with contour bake 1 \
    view -70.8615,41.4482,14.5 size {640 480} flags {--no-other --safety 8 --safety-depth 8 --shallow 5 --deep 20} \
    setting "A chart library that was baked before, safety contour 8 m, display category Standard." \
    rings {{-70.8685245 41.443145 11} {-70.8527 41.4544 11}} \
    rule "S-52 PresLib 13.2.19: a danger in safe water stays on the display in each category." done {2332902a f5367e7e} fix "On the main branch." \
    now "Pale water around the north point of the island, with no danger in it." \
    fixed "The same water with two isolated danger symbols."]

cause no-sounding [dict create \
    title "A wreck of unknown depth counts as deep" \
    risk "A dangerous wreck with no measured depth is not on the standard display." \
    look "The magenta symbol in the middle of the sound. The question mark says that the position is approximate." \
    found "The checks of this rule pass now." \
    chart US5MA1EL scale 12000 place "Vineyard Sound, Massachusetts" \
    view -70.5594,41.527641,14.5 flags [concat --no-other $seaman] \
    setting "Safety contour 10 m, display category Standard." rings {{-70.566712 41.527641 13}} \
    rule "S-52 PresLib 13.2.3: a danger with no sounding gets a careful depth." done {d0b7f33e} fix "On the main branch." \
    now "Pale water of more than 20 m with no danger in it." \
    fixed "The same water with the isolated danger symbol and a question mark."]

cause across [dict create \
    title "A danger on the edge of safe water is missing" \
    risk "A danger that lies partly in safe water is not on the standard display." \
    look "The dashed box with the magenta symbol, across the thick line of the safety contour." \
    found "The checks of this rule pass now." \
    chart US4FL1EU scale 45000 place "Big Pine Shoal, Florida Keys" \
    view -81.337,24.5572,13 flags [concat --no-other $seaman] \
    setting "Safety contour 10 m, display category Standard." rings {{-81.33075 24.5562 24 0 -12}} \
    rule "S-52 PresLib 13.2.19: one area of safe water below a danger is enough." done {b2825179} fix "On the main branch." \
    now "The safety contour with a light, and no danger west of it." \
    fixed "An obstruction area with a dashed limit and the isolated danger symbol."]

cause zoom-out [dict create \
    title "Dangers go away when the mariner zooms out" \
    risk "Rocks in safe water leave the display at a small scale, so a view of the full route does not show them." \
    look "The group of magenta symbols. The left picture has two of them, and the right picture has each one." \
    chart US5NJ1TN scale 12000 place "Off Long Branch, New Jersey" \
    view -73.9715,40.2815,13.5 flags [concat --no-other $seaman] \
    setting "Safety contour 10 m, display category Standard, zoomed out past the scale that the chart gives for these rocks." \
    rings {{-73.9712 40.2782 26}} \
    rule "S-52 PresLib 13.2.19: a danger in safe water stays at each scale." done {f5367e7e} fix "On the main branch." \
    now "Two isolated danger symbols off the coast." \
    fixed "The same water with a group of six symbols near the shore."]

cause approximate [dict create \
    title "A wreck does not show that its position is uncertain" \
    risk "The mariner passes close to a wreck that can be in another place." \
    look "The question mark on a thin line at the wreck." \
    found "The checks of this rule pass now." \
    chart US5FL2FO scale 12000 place "East Pass, Gulf coast of Florida" \
    view -84.6260,29.7163,16 flags {--safety 5 --safety-depth 5 --shallow 5 --deep 20} \
    setting "Safety contour 5 m, all display categories." rings {{-84.6254722 29.7160556 32 -5 -7}} \
    rule "S-52 PresLib 13.2.8 and the S-101 rule QUAPNT02: an uncertain position has a mark." done {d40927d7} fix "On the main branch." \
    now "A wreck with the depth 5.1 m and no other mark." \
    fixed "The same wreck with a line to a question mark."]

group "Bridges, cables, and gates"

cause bridge [dict create \
    title "A bridge does not show its height" \
    risk "The mariner cannot read on the display if the ship fits under the bridge, and gets no alert when it does not fit." \
    look "The text V.clr cl 1.2: closed, this bridge is 1.2 m above the water level that the chart uses for heights." \
    found "The checks of this rule pass now." \
    chart US5ILMID scale 10000 place "Hilton Bridge, Wilmington, North Carolina" \
    view -77.9481401,34.2587081,17 flags {--no-soundings} \
    setting "Soundings off, all display categories." rings {{-77.94814 34.2587 30 10 -4}} \
    rule "S-101 rules SpanFixed and SpanOpening: the clearances are important text." done {31a75824} fix "On the main branch." \
    now "The bridge with its name and no height." \
    fixed "The bridge with its name and the closed height of 1.2 m."]

cause cable [dict create \
    title "A power cable over the water does not show its safe height" \
    risk "The mariner does not see how high a mast can be under a live cable." \
    look "The text sf clr 25.9: the safe height is 25.9 m. The line of a power cable is black when its height is known." \
    found "The checks of this rule pass now." \
    chart US5CHSFE scale 12000 place "Near Charleston, South Carolina" \
    view -79.8328,32.9235,17 flags {} \
    setting "All display categories." rings {{-79.83252 32.92431 30 10 0}} \
    rule "S-101 rule CableOverhead: the safe clearance comes before the others." done {1be7ebce} fix "On the main branch." \
    now "A gray dashed line across the river bank with no text." \
    fixed "A black dashed line with the text sf clr 25.9."]

cause gate [dict create \
    title "A gate does not show the height of its passage" \
    risk "The mariner does not see the height limit of a gate in a canal." \
    look "The text V.clr op 7.3: the open gate has a height of 7.3 m." \
    found "The checks of this rule pass now." \
    chart US5NYC6K scale 12000 place "Guard Gate 1, Waterford, New York" \
    view -73.7093,42.8033,17 flags {} setting "All display categories." rings {{-73.70882 42.80349 34 19 -9}} \
    rule "S-101 rule Gate: an open gate has its vertical clearance as text." \
    done {f3cfcd7a} fix "On the main branch." \
    now "The gate with the text H.clr op 18.2." \
    fixed "The gate with the text V.clr op 7.3."]

group "Lights"

cause arcs [dict create \
    title "A red sector hides below a white sector" \
    risk "The mariner does not see on the display that the light warns with red in some directions." \
    look "The red arc outside the yellow arc. A white light has a yellow arc on the display." \
    found "The checks of this rule pass now." \
    chart US5PR2KG scale 12000 place "Cabeza de Perro Light, Puerto Rico" \
    view -65.576393,18.249641,15 flags {--no-other} setting "Display category Standard." rings {{-65.576393 18.249641 30}} \
    rule "S-52 PresLib 13.2.4: the arc of the smaller sector moves out." done {83279ac7} fix "On the main branch." \
    now "One yellow arc around the light." \
    fixed "A yellow arc and a red arc outside it."]

cause directional [dict create \
    title "A directional light is not on the display" \
    risk "The mariner does not see that this beacon has a light, or how it flashes." \
    look "The text Oc W 4s9.1m beside the beacon, and a small magenta symbol at its foot." \
    found "The checks of this rule pass now." \
    chart US5MA1EJ scale 12000 place "Woods Hole Pass Directional Light, Massachusetts" \
    view -70.67125,41.52145,17 flags {--no-soundings} setting "Soundings off, all display categories." rings {{-70.67125 41.52145 34 22 0}} \
    rule "S-52 PresLib 13.2.4: such a light shows a question mark and its description." \
    done {90d347bc} fix "On the main branch." \
    now "A beacon with no light." \
    fixed "The beacon with the description of its light."]

group "Objects with the wrong symbol"

cause dates [dict create \
    title "A seasonal buoy looks as if it is there all year" \
    risk "The mariner looks for a buoy that is not in the water in this season." \
    look "The magenta letter d in a box. It says that the object has dates." \
    found "The checks of this rule pass now." \
    chart US5BALAD scale 12000 place "Craighill Channel, Chesapeake Bay, Maryland" \
    view -76.3985,39.1270,15.5 flags {--no-soundings} setting "Soundings off, all display categories, no viewing date." \
    rings {{-76.4016781 39.1285733 12 -10.5 14} {-76.3929108 39.1261039 12 -10.5 14}} \
    rule "S-52 PresLib 10.4.1.1: an object with dates has a mark." done {67f16368} fix "On the main branch." \
    now "A green and a red buoy with no other mark." \
    fixed "The same buoys, each with a line to the letter d in a box."]

cause foul [dict create \
    title "Foul ground looks like a danger to ships" \
    risk "Ground that a ship can pass over looks like a danger, and hides the real dangers beside it." \
    look "The gray symbols with a number mark in place of the magenta symbols and the blue areas." \
    found "The checks of this rule pass now." \
    chart US5NYCRH scale 12000 place "Hudson River at Poughkeepsie, New York" \
    view -73.9455,41.7098,16.5 flags {--no-soundings} setting "Soundings off, all display categories." \
    rings {{-73.9459 41.7097 16} {-73.9442 41.7098 24}} \
    rule "S-101 rule FoulGround and S-65 6.2.2: foul ground has a class of its own." done {6a5e3ab7} fix "On the main branch." \
    now "Blue areas with thick dashed limits and two isolated danger symbols." \
    fixed "Gray symbols of foul ground with thin limits."]

cause quality [dict create \
    title "The quality of the survey is missing" \
    risk "The mariner does not see that the depths come from an old or a poor survey." \
    look "The symbols with two stars in the bay. Two stars are a poor survey, and six are the best one." \
    found "The checks of this rule pass now." \
    chart US4DE1AC scale 45000 place "Rehoboth Bay, Delaware" bake 1 with after \
    view -75.120,38.668,13.8 flags {--dq --no-soundings --safety 0 --no-names --no-light-text --no-other-text} \
    setting "A chart library, survey quality on, soundings and texts off, safety contour 0 m. The zones of this chart have a deepest depth of 0 m." \
    rings {{-75.120 38.668 50}} \
    rule "S-101 rule QualityOfBathymetricData: a zone shows when the safety contour is in its depths." done {2aa5eb5b} fix "On the main branch." \
    now "The bay with buoys and no symbol of the quality." \
    fixed "The bay with rows of star symbols."]

cause turbine [dict create \
    title "A wind turbine looks like any landmark" \
    risk "The mariner looks for a tower and not for a turbine with turning blades." \
    look "The turbine at each of the two lights, in place of a circle." \
    found "The checks of this rule pass now." \
    chart US5RI1BE scale 12000 place "Block Island Wind Farm, Rhode Island" \
    view -71.5345,41.1080,15.5 flags {--no-soundings} setting "Soundings off, all display categories." rings {{-71.5376389 41.1063306 14} {-71.5290611 41.11015 14}} \
    rule "S-101 rule WindTurbine and S-65 4.8.15." done {6a5e3ab7} fix "On the main branch." \
    now "Two circles with a point." \
    fixed "Two symbols of a wind turbine."]

cause wind-farm [dict create \
    title "A wind farm at sea has a general caution symbol" \
    risk "The mariner does not see what is inside the marked area." \
    look "The gray circle with a turbine in the middle of the area." \
    found "The checks of this rule pass now." \
    chart US3VA1AD scale 180000 place "Coastal Virginia Offshore Wind" \
    view -75.35,36.9084,11 flags {--no-soundings} setting "Soundings off, all display categories." rings {{-75.35 36.9084 18}} \
    rule "S-101 rule OffshoreProductionArea." done {6d68b407} fix "On the main branch." \
    now "The area with its limits and no symbol of a wind farm." \
    fixed "The area with the symbol of a wind farm in the middle."]

cause mooring [dict create \
    title "Moorings for small boats look like an anchorage for ships" \
    risk "A ship can plan to anchor in a field of moored boats." \
    look "The gray circle with a mooring buoy in place of the anchor, and the limits with no anchors." \
    found "The checks of this rule pass now." \
    chart US5FL6HK scale 12000 place "St. Lucie River, Florida" \
    view -80.2622,27.1975,16.5 flags {--no-soundings --no-names} setting "Soundings and names off, all display categories." rings {{-80.2615 27.1983 18 3 0}} \
    rule "S-101 rule MooringArea and S-65 9.2.1." done {2d92b988} fix "On the main branch." \
    now "A large anchor and limits with small anchors." \
    fixed "The symbol of a mooring area and limits with no anchors."]

cause seagrass [dict create \
    title "Seagrass shows as kelp" \
    risk "The mariner gets the wrong idea of the bottom, and seagrass is often protected." \
    look "The tufts of grass in place of the lying branches of kelp." \
    found "The checks of this rule pass now." \
    chart US5BALDF scale 12000 place "Sandy Point, Bush River, Maryland" \
    view -76.26059,39.34819,15.5 flags {--no-soundings} setting "Soundings off, all display categories." rings {{-76.2596 39.34805 15} {-76.2641 39.3515 15 -1 9}} \
    rule "S-101 rules WeedKelp and Seagrass, and S-65 7.2.2." done {6a5e3ab7} fix "On the main branch." \
    now "Two symbols of kelp at the shore." \
    fixed "Two symbols of seagrass at the shore."]

cause distance [dict create \
    title "A point in the water looks like a real mark" \
    risk "The mariner looks for a distance mark that is only a point on the chart." \
    look "The magenta circle of a point with no mark, in place of the black circle of a mark that is there." \
    found "The checks of this rule pass now." \
    chart US5NC1BF scale 10000 place "Intracoastal Waterway, mile 315, North Carolina" \
    view -78.1282,33.9245,18 flags {--no-names --no-other-text} setting "Names and texts off, all display categories." rings {{-78.1282137 33.9245419 12}} \
    rule "S-101 rule DistanceMark and S-65 4.4." done {f5797ac5} fix "On the main branch." \
    now "A black circle in the channel." \
    fixed "A magenta circle at the same place."]

cause pier [dict create \
    title "The uncertain edge of a pier looks exact" \
    risk "The mariner does not see that this edge can be in another place." \
    look "The row of small boxes on the edge at the shore. It is the line of an approximate position." \
    found "The checks of this rule pass now." \
    chart US5BGRHE scale 12000 place "Searsport Harbor, Maine" \
    view -68.8772,44.4643,17.5 flags {--no-soundings} setting "Soundings off, all display categories." rings {{-68.87765 44.4648 24}} \
    rule "S-101 rule SLCONS04: each edge has the line of its own accuracy." done {c27d5583} fix "On the main branch." \
    now "The edge at the shore as a plain dashed line." \
    fixed "The edge at the shore as a row of small boxes."]

cause telephone [dict create \
    title "A telephone cable looks like a power cable" \
    risk "The mariner reads the wrong kind of cable. An anchor must stay clear of both kinds." \
    look "The jagged marks in the line. A power cable and a cable of unknown kind have them, and the right picture does not." \
    found "The checks of this rule pass now." \
    chart US5FL5WP scale 12000 place "Off Boca Raton, Florida" \
    view -80.0345,26.3915,16.5 flags {--no-soundings} setting "Soundings off, all display categories." rings {{-80.0345 26.3917 34}} \
    rule "S-101 rule CableSubmarine." done {23c77dcb} fix "On the main branch." \
    now "A cable with jagged marks in its line." \
    fixed "The same cable with waves and no jagged marks."]

# ---- the causes with no picture -------------------------------------------

set none "No NOAA chart in our set of 2,855 has this case."
set setup "The fault is in the test program, so there is no wrong chart to show."
bare line-mark "The symbol of a danger on a line is not in its middle" \
    {"the symbol of a danger on a line is at a corner or at the end of the line. It must be at the middle."} "The symbol stands at a corner or at the end of the line. The line itself is right."
bare scale-switch "Buoys and depth numbers stay hidden with the smallest scale off" \
    {"an object such as a buoy stays hidden at small scales when the mariner turns off the smallest scale of the objects. Wrecks, rocks, and obstructions show."} "The tiles far below the scale of a chart have no buoy and no depth number that its smallest scale hides there. The dangers are in each tile."
bare native-empty "A program in Tcl gets an empty chart" \
    {"the Tcl package opens a chart of the new specification as an empty chart, with no message. The program tile57 draws it."} "The program shows no chart and no message, and only for charts of the new specification."
bare no-updates "A program in Tcl gets a chart without its updates" \
    {"the Tcl package opens a chart without its updates, with no message. The program tile57 uses them."} "An update can have a new wreck. A program that uses the Tcl package does not show it."
bare lost-update "An update of a new chart is left out" \
    {"an update of a chart of the new specification with another scale of its depths is left out, with no message."} "The update can have a new danger."
bare start-dangers "Dangers in shallow water have no symbol at the start" \
    {"at the start, tile57 does not mark dangers in shallow water. The decision to mark them is made, and the change is in work."} "The check shows it. There is no picture of it yet."
bare mangroves "Mangroves are not an obstruction" \
    {"mangroves show as ordinary plants. They must be an obstruction in the display base."} "The check shows it. There is no picture of it yet."
bare weir "A weir under water does not show as a dam" \
    {"a weir under water shows as an obstruction and not as a dam."} "The check shows it. There is no picture of it yet."
bare volcano "A volcano under water has no symbol of its own" \
    {"an active volcano under water shows as an ordinary danger, without the symbol of a volcano."} "The check shows it. There is no picture of it yet."
bare discolored "Discolored water has a general symbol" \
    {"discolored water shows as a general caution area."} "The check shows it. There is no picture of it yet."
bare dredged-date "A dredged area does not show its date" \
    {"a dredged area does not show the date of its depth."} "The check shows it. There is no picture of it yet."
bare survey-break "The break between two surveys is not a line" \
    {"the break between two surveys shows as an area with no survey, and not as a line."} "The check shows it. There is no picture of it yet."
bare unknown-line "The line of an unknown object is missing" \
    {"a line or an area of an unknown class shows one question mark, and not its line of question marks."} "The check shows it. There is no picture of it yet."
bare new-object "A new object shows only its text" \
    {"the symbol of a new object lies below the water, so only its text shows."} "A virtual aid to navigation is such an object: its name is on the chart, and its symbol is not."
bare buoyage "The direction of buoyage does not show" \
    {"the arrow and the limit of a local direction of buoyage do not show."} "The check shows it. There is no picture of it yet."
bare no-speed "A tidal stream with no speed shows a question mark" \
    {"a tidal stream with no speed in the chart shows the question mark."} "The check shows it. There is no picture of it yet."
bare chain "The chain of a mooring shows a question mark" \
    {"the chain of a mooring shows the question mark."} "The check shows it. There is no picture of it yet."
bare mooring-wall "A mooring wall shows as piles" \
    {"a wall for the mooring of ships shows as a row of piles."} "The check shows it. There is no picture of it yet."
bare shared-edge "Two lines show on a shared edge" \
    {"where two objects share an edge, both lines show. Only the line of the higher priority must show."} "The check shows it. There is no picture of it yet."
bare area-sign "The symbol of an area shows where it does not fit" \
    {"the symbol of an area shows also at a scale where the area is too small for it. It must show only where it fits."} "The check shows it. There is no picture of it yet."
bare radar-depths "Depth numbers lie below a radar picture" \
    {"with a radar picture on, the depth numbers lie below it. They must be over it."} "The pictures on this page have no radar picture."
bare area-pick "The data answer leaves out an area" \
    {"the data answer at a position leaves out an area that draws nothing at that position."} "The check shows it. There is no picture of it yet."

other setup-soundings "The test program gets no soundings" \
    {"Test setup, not the chart: the test program gets no answer for soundings from tile57, so it cannot check them. The chart draws soundings."} \
    "$setup The pictures on this page show soundings."
other setup-lights "The test program finds a wrong size of a light figure" \
    {"Test setup, not the chart: the test program finds the arc, the ring, or the leg of a light at a wrong distance. The drawing instructions of tile57 have the right size."} $setup
other open-order "The answer has the objects in another order" \
    {"Not known yet if the fault is in tile57 or in the test setup: the answer to the test has the objects in another order than the specification, or has both of two lines at the same place. The drawn picture was not checked."} \
    "It is not decided if the chart is wrong, so a picture can mislead."
other open-settings "The start settings are not those of the S-101 catalogue" \
    {"Open decision: before the mariner sets anything, tile57 starts with other settings than the S-101 catalogue names. Each setting itself passes its checks."} \
    "Each setting draws correctly. The open question is which one to start with."
other unknown-class "The test program gets no unknown object" \
    {"Test setup, not the chart: the test program gets no answer for an object of an unknown class. The chart shows its question mark."} ""
other old-name "A test chart has an older name" \
    {"Test setup, not the chart: the test chart uses a name of an older catalogue for the kind of area, so the area shows the question mark."} ""
other topmark-group "The answer gives one group of a topmark" \
    {"Test setup, not the chart: the answer gives only one of the two groups of a topmark: the group of its buoy, and not the group of the topmarks."} ""
other known-partly "A danger of known depth partly in water with no survey" \
    {"Open decision: a danger with a known depth lies partly in water with no survey and partly in unsafe water. tile57 gives it the isolated danger symbol, and the test does not."} ""

# ---- the successes --------------------------------------------------------

set good {}
# good ID BODY: one place where tile57 draws what the rule asks. The program
# of -before draws it, which is the build of the results. The keys are those
# of a cause, with these for the texts and the page:
#   subject   the subject of the page (tools/conformance/rules.txt)
#   rules     the rules whose checks prove it, as "SPEC CLAUSE" of rules.txt
#   asks      what the rule asks
#   draws     what tile57 draws at this place
#   now       the text of the picture for a reader who cannot see it
#   flags2 caption caption2 now2   a second picture of the same place
proc good {id body} {
    lappend ::good [dict merge {bake 0 flags {} setting "The start values of the program." rings {} flags2 {} caption "What tile57 draws" caption2 {} now2 {}} $body [list id $id]]
}

good wreck [dict create subject dangers rules {"S-52 13.2.19" "S-101 UDWHAZ05" "S-101 WRECKS05"} \
    title "A wreck in deep water has a symbol of its own" \
    asks "A wreck that is not deeper than the safety contour and lies in safe water has the isolated danger symbol. It stays on the display in each category." \
    draws "The magenta symbol with a cross. The wreck is 7.6 m deep, and the water around it is at least 10 m deep." \
    chart US5MA1DH scale 12000 place "South of Nashawena Island, Massachusetts" \
    view -70.8255,41.4370,15 flags [concat --no-other $seaman] \
    setting "Safety contour 10 m, display category Standard." rings {{-70.8245092 41.4368332 12}} \
    now "Pale water south of an island, with the isolated danger symbol in the middle."]

good rocks [dict create subject dangers rules {"S-52 13.2.5" "S-101 OBSTRN07" "S-101 UnderwaterAwashRock"} \
    title "Rocks near the shore show one by one" \
    asks "A rock has a symbol that depends on its depth and on the water level." \
    draws "A black star for each rock that covers and uncovers with the tide or is level with low water, and a thick dashed line around the foul area." \
    chart US5MA1RG scale 12000 place "Phillips Point, Swampscott, Massachusetts" \
    view -70.893,42.460,15.5 flags [concat --no-names --no-other-text $seaman] \
    setting "Safety contour 10 m, names off, all display categories." rings {} \
    now "A rocky point with many black stars in shallow water, and soundings in the deeper water."]

good contour [dict create subject depths rules {"S-52 13.2.1" "S-52 3.2.2" "S-52 13.2.14" "S-101 DEPARE03" "S-101 SEABED01"} \
    title "The safety contour follows the depth that you select" \
    asks "A thick line is between the safe and the unsafe water, and the water changes its color there. The line follows the depth that the mariner selects, or the next deeper contour when the chart does not have that depth." \
    draws "The thick gray line around the shoal. With 5 m, the shoal is smaller. The wreck of 5.7 m has its isolated danger symbol with 10 m, and not with 5 m." \
    chart US5MA1EL scale 12000 place "Hedge Fence, Nantucket Sound, Massachusetts" \
    view -70.548,41.4955,14.5 flags [concat --no-other $seaman] flags2 {--no-other --safety 5 --safety-depth 5 --shallow 5 --deep 20} \
    caption "Safety contour 10 m" caption2 "Safety contour 5 m" \
    setting "Display category Standard." rings {} \
    now "A long shoal in dark blue with a thick line around it, and a wreck symbol beside it." \
    now2 "The same shoal, smaller, with the thick line closer to its shallow part."]

good soundings [dict create subject depths rules {"S-52 13.2.15" "S-101 SNDFRM04"} \
    title "Shallow soundings are bold, and deep ones are pale" \
    asks "A sounding of the safety depth or less has bold figures, and a deeper one has pale figures." \
    draws "Black figures to 10 m and gray figures below 10 m. The safety contour is between them." \
    chart US5MA1RG scale 12000 place "Nahant Bay, Massachusetts" \
    view -70.905,42.457,15 flags [concat --no-names --no-other-text $seaman] \
    setting "Safety depth and safety contour 10 m, names off, all display categories." rings {} \
    now "Black depth figures on the left of the safety contour and gray figures on the right."]

good sectors [dict create subject lights rules {"S-52 13.2.4" "S-101 LightSectored"} \
    title "A lighthouse shows its red and white sectors" \
    asks "The colored arcs show from which side a mariner sees each color. A white light has a yellow arc on the display." \
    draws "Two red arcs and two yellow arcs around the lighthouse, with a dashed line at each limit." \
    chart US5MD1LC scale 12000 place "Thomas Point Shoal Light, Chesapeake Bay, Maryland" \
    view -76.43589,38.89898,15 size {480 360} flags {--no-other --no-names --no-light-text} \
    setting "Names and light texts off, display category Standard." rings {} \
    now "A lighthouse in the water with a ring of two red and two yellow arcs."]

good cardinal [dict create subject buoys rules {"S-101 CardinalBuoy"} \
    title "Cardinal buoys show on which side the safe water is" \
    asks "A north buoy has two cones that point up. A south buoy has two cones that point down. The black and yellow parts are different too. The safe water is north of a north buoy and south of a south buoy." \
    draws "The north buoy is north of the ledge, and the south buoy is south of it." \
    chart US5ME3HH scale 12000 place "Half Tide Ledge near Eastport, Maine, at the border to Canada" \
    view -66.945,44.9535,16 flags {--no-soundings --no-names} \
    setting "Soundings and names off, all display categories." rings {{-66.9438945 44.955291 12 0 -2} {-66.9458183 44.9516729 12 0 -2}} \
    now "A ledge with two rocks, a black and yellow buoy above it, and another one below it."]

good channel [dict create subject buoys rules {"S-101 LateralBuoy"} \
    title "Red and green buoys mark the two sides of a channel" \
    asks "A buoy at the side of a channel has its shape and its color." \
    draws "Pairs of a red and a green buoy along the channel, each with the flare of its light." \
    chart US3EC08M scale 200000 place "Southern approach of the Chesapeake Bay, Virginia" \
    view -75.846,36.862,13.5 flags {--no-soundings --no-names --no-light-text} \
    setting "Soundings, names, and light texts off, all display categories." rings {} \
    now "A channel with pairs of red and green buoys."]

good lanes [dict create subject routes rules {"S-101 TrafficSeparationSchemeLanePart" "S-101 TrafficSeparationSchemeBoundary" "S-101 DeepWaterRoutePart"} \
    title "Traffic lanes show the direction of the ships" \
    asks "Each lane has an arrow in the direction of its traffic. The outer limit is a dashed magenta line. A deep water route has the letters DW." \
    draws "Arrows toward the sea in one lane, arrows toward the bay in the other lane, and the deep water route between the two lanes." \
    chart US3EC08M scale 200000 place "Southern approach of the Chesapeake Bay, Virginia" \
    view -75.865,36.865,12.5 flags {--no-soundings --no-names --no-light-text --no-other-text} \
    setting "Soundings and texts off, all display categories." rings {} \
    now "Two traffic lanes with arrows in opposite directions, and a marked channel between them."]

good anchorage [dict create subject areas rules {"S-101 AnchorageArea" "S-101 PrecautionaryArea" "S-52 8.6.1"} \
    title "Anchorages have an anchor and a limit" \
    asks "An anchorage has an anchor in its middle. With symbolized limits, it has anchors too, so that one sees on which side the area is." \
    draws "Three round anchorages in an area where ships must take care." \
    chart US4FL2QF scale 45000 place "Off Jacksonville, Florida" \
    view -81.277,30.4438,14 flags {--no-soundings --no-names --no-other-text} \
    setting "Soundings and texts off, all display categories." rings {} \
    now "Three circles with an anchor in each, inside an area with thin magenta stripes."]

good coast [dict create subject coast rules {"S-101 Coastline" "S-101 LandArea" "S-101 Landmark" "S-101 ShorelineConstruction"} \
    title "The coast, the drying shore, and a lighthouse" \
    asks "Land, the shore that dries at low water, and the water have different colors. A landmark that one sees from far away is black." \
    draws "The island in light brown, the drying shore in green, and the lighthouse in black." \
    chart US4CT1AA scale 45000 place "Fayerweather Island, Bridgeport, Connecticut" \
    view -73.2165,41.1430,16 flags {--no-soundings --no-light-text --no-other-text} \
    setting "Soundings off, all display categories." rings {} \
    now "A narrow island with a green shore, a black lighthouse, and rocks along its east side."]

good bridges [dict create subject bridges rules {"S-101 Bridge" "S-52 14.2"} \
    title "Bridges stay on the display" \
    asks "A bridge is in the group of objects that the mariner cannot turn off." \
    draws "Two bridges over the river as thick gray lines, also with all other information off." \
    chart US4CT1AD scale 45000 place "Connecticut River at Old Saybrook, Connecticut" \
    view -72.348,41.314,15 flags {--no-soundings --no-other --no-names} \
    setting "Soundings and names off, display category Standard." rings {} \
    now "A river between two banks, with one bridge in the north and one in the south."]

good names [dict create subject text rules {"S-52 14.4" "S-52 9.1" "S-57 OBJNAM"} \
    title "Names of places and of buoys" \
    asks "The name of a place, a buoy, or a beacon is on the chart, and the mariner can turn the names off." \
    draws "Upright letters for land and buoys, and slanted letters for water and shoals." \
    chart US5MA1RG scale 12000 place "Phillips Point and Dread Ledge, Massachusetts" \
    view -70.900,42.4615,14.5 flags [concat --no-other $seaman] \
    setting "Safety contour 10 m, display category Standard." rings {} \
    now "A coast with the names of its points and beaches, and of its buoys."]

good currents [dict create subject seabed rules {"S-101 TidalStreamFloodEbb"} \
    title "Tidal streams have an arrow and a speed" \
    asks "A tidal stream has an arrow in its direction, and its highest speed in knots when the chart gives it. The arrow of the flood has feathers, and the arrow of the ebb has none." \
    draws "Arrows of the flood and of the ebb. Most of them have a speed, from 0.4 to 1.3 knots." \
    chart US4MD40M scale 80000 place "Potomac River at Piney Point, Maryland" \
    view -76.540,38.1085,13 flags {--no-soundings --no-names --no-light-text} \
    setting "Soundings, names, and light texts off, all display categories." rings {} \
    now "A wide river with thin arrows, most of them with a number and the letters kn."]

good night [dict create subject display rules {"S-64 3.3.8"} \
    title "Night colors are dark" \
    asks "The display has colors for day, dusk, and night. At night the picture is dark, so that the mariner still sees the sea outside." \
    draws "The same place in the colors of the day and of the night." \
    chart US4NY1AQ scale 45000 place "Statue of Liberty, New York Harbor" \
    view -74.045,40.69,14.5 flags {--no-soundings --no-names --no-other-text --no-light-text} \
    flags2 {--palette night --no-soundings --no-names --no-other-text --no-light-text} \
    caption "Day" caption2 "Night" \
    setting "Soundings and texts off, all display categories." rings {} \
    now "New York Harbor in light blue and brown." \
    now2 "The same harbor in very dark colors."]

# ---- the pictures ---------------------------------------------------------

set img [file join $opt(-out) img]
set work [expr {$opt(-keep) ne "" ? $opt(-keep) : [file join $root zig-out conformance-pictures]}]
file mkdir $img $work

proc chartFile {cell} {
    set f [file join $::opt(-enc) $cell $cell.000]
    if {![file exists $f]} {die "no chart $f: get https://charts.noaa.gov/ENCs/$cell.zip"}
    return $f
}

proc sizeOf {c} {return [expr {[dict exists $c size] ? [dict get $c size] : $::normal}]}

# The view and the scale of the symbols of cause C. The view of a chart file
# with 512 px or more on each side was chosen with a program that drew it
# two times as large, so it needs one zoom more.
proc viewOf {c} {
    lassign [split [dict get $c view] ,] lon lat zoom
    if {[dict get $c bake] || [tcl::mathfunc::min {*}[sizeOf $c]] < 512} {return [list $lon $lat $zoom 2]}
    return [list $lon $lat [expr {$zoom + 1}] 4]
}

# The rings of cause C in percent of its picture. A view of zoom Z has
# 256 * 2^Z px around the earth.
proc ringsOf {c} {
    lassign [viewOf $c] lon0 lat0 zoom
    lassign [sizeOf $c] w h
    set world [expr {256 * 2 ** $zoom}]
    set out {}
    foreach r [dict get $c rings] {
        lassign [concat $r {0 0}] lon lat width dx dy
        set x [expr {50 + ($lon - $lon0) / 360 * $world / $w * 100 + $dx}]
        set y [expr {50 + ([mercator $lat] - [mercator $lat0]) * $world / $h * 100 + $dy}]
        lappend out [jlist [list [format %.1f $x] [format %.1f $y] $width]]
    }
    return [jlist $out]
}
proc mercator {lat} {
    set pi 3.141592653589793
    set a [expr {$lat * $pi / 180}]
    return [expr {(1 - log(tan($a) + 1 / cos($a)) / $pi) / 2}]
}

# Draw cause C with the program WHICH into OUT.webp.
proc draw {c which out} {
    set program $::opt(-$which)
    if {$program eq ""} {die "[dict get $c id] needs -$which PROGRAM"}
    set src [chartFile [dict get $c chart]]
    set id [dict get $c id]
    if {[dict get $c bake]} {
        set lib [file join $::work $id-$which]
        file delete -force $lib
        exec $program bake $src -o $lib 2>@1
        set src $lib
    }
    set size [sizeOf $c]
    set png [file join $::work [file tail $out].png]
    lassign [viewOf $c] lon lat zoom scale
    exec $program png $src --view $lon,$lat,$zoom --size [join $size x] --scale $scale {*}[dict get $c flags] -o $png 2>@1
    exec cwebp -quiet -q 80 -m 6 $png -o $out.webp
    if {$::opt(-keep) eq ""} {file delete $png}
}

set seen {}
proc reasons {list start} {
    set out {}
    foreach r $list {
        set text "$start$r"
        if {$text ni $::notes} {die "no such reason in notes.json: $text"}
        if {[dict exists $::seen $text]} {die "two causes have the reason: $text"}
        dict set ::seen $text 1
        lappend out [jstr $text]
    }
    return [jlist $out]
}

set notes [noteTexts [file join $root tools conformance notes.json]]
set fault "Fault of tile57: "
set jgroups {}
foreach {title causes} $groups {
    set list {}
    foreach c $causes {
        set id [dict get $c id]
        if {$opt(-only) in [list "" $id]} {
            if {$opt(-before) ne ""} {draw $c before [file join $img $id-now]}
            draw $c [dict get $c with] [file join $img $id-fixed]
            puts "$id: done"
        }
        lappend list [jobj [list \
            id [jstr $id] title [jstr [dict get $c title]] risk [jstr [dict get $c risk]] look [jstr [dict get $c look]] \
            reasons [reasons [dict get $c reasons] $fault] found [jstr [dict get $c found]] \
            cell [jstr [dict get $c chart]] scale [dict get $c scale] place [jstr [dict get $c place]] \
            setting [jstr [dict get $c setting]] rule [jstr [dict get $c rule]] fix [jstr [dict get $c fix]] \
            {*}[expr {[llength [dict get $c done]] ? [list done [jlist [lmap r [dict get $c done] {jstr $r}]]] : {}}] \
            size [jlist [sizeOf $c]] rings [ringsOf $c] \
            before [jstr img/$id-now.webp] alt_before [jstr [dict get $c now]] \
            after [jstr img/$id-fixed.webp] alt_after [jstr [dict get $c fixed]]] "      "]
    }
    lappend jgroups "{\n    \"title\": [jstr $title],\n    \"causes\": [jlist $list]}"
}
proc rows {rows start} {
    set out {}
    foreach r $rows {
        lassign $r id title reasons why
        lappend out "\n    [jobj [list id [jstr $id] title [jstr $title] reasons [reasons $reasons $start] why [jstr $why]] "    "]"
    }
    return [jlist $out]
}
set doc [jobj [list format 1 before [jstr $now] fixed [jstr $fixed] groups [jlist $jgroups] bare [rows $bare $fault] other [rows $other ""]]]
foreach n $notes {
    if {[string match "$fault*" $n] && ![dict exists $seen $n]} {die "no cause has the reason: $n"}
}
set f [open [file join $opt(-out) failures.json] w]
fconfigure $f -encoding utf-8 -translation lf
puts $f $doc
close $f
puts "[file join $opt(-out) failures.json]"

# ---- the pictures of the successes ----------------------------------------

set which [expr {$opt(-before) ne "" ? "before" : "after"}]

set list {}
foreach c $good {
    set id [dict get $c id]
    if {$opt(-only) in [list "" $id]} {
        draw $c $which [file join $img $id-good]
        if {[dict get $c flags2] ne ""} {
            draw [dict replace $c flags [dict get $c flags2]] $which [file join $img $id-good2]
        }
        puts "$id: done"
    }
    set pairs {}
    foreach k {id subject title asks draws place setting} {lappend pairs $k [jstr [dict get $c $k]]}
    lappend pairs cell [jstr [dict get $c chart]] scale [dict get $c scale] \
        rules [jlist [lmap r [dict get $c rules] {jstr $r}]] size [jlist [sizeOf $c]] rings [ringsOf $c]
    set shots [list [jobj [list src [jstr img/$id-good.webp] caption [jstr [dict get $c caption]] alt [jstr [dict get $c now]]] "      "]]
    if {[dict get $c flags2] ne ""} {
        lappend shots [jobj [list src [jstr img/$id-good2.webp] caption [jstr [dict get $c caption2]] alt [jstr [dict get $c now2]]] "      "]
    }
    lappend list [jobj [concat $pairs [list shots [jlist $shots]]] "    "]
}
set f [open [file join $opt(-out) successes.json] w]
fconfigure $f -encoding utf-8 -translation lf
puts $f [jobj [list format 1 engine [jstr $now] pictures [jlist $list]]]
close $f
puts "[file join $opt(-out) successes.json]"
