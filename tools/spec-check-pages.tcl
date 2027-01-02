# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# The page of each check, for tools/spec-page.tcl, which reads this file.
#
#   tclsh tools/spec-page.tcl checks OUTDIR ?ID ...?
#
# writes OUTDIR/check/ID.html for each check of OUTDIR/results.json, or for
# the ones that the call names, and OUTDIR/check/signs.css. The docs build
# runs it. The pages are not in git: they are thousands of files, and each
# one comes from the files below.
#
#   results.json        the title, the rule, the result, the history
#   failures.json       the same fault on a real chart, before and after
#   successes.json      the same rule on a real chart
#   shots/ID.webp       the picture of the check: 4 wide to 3 high, with the
#                       place of the check in the middle
#   tools/conformance/looks.json   the words that a person writes
#   the submodule vendor/S-101_Portrayal-Catalogue   the signs
#
# A page needs only results.json. With a picture and no words, the page has
# the picture. With words and no picture, it says why, and has the words.
#
# looks.json, format 1. `checks` has an object for the public ID of a
# check. Each key can be absent:
#   says    the title in plain words, when the title of the suite has the
#           name of a sign or of a color
#   sign    the sign of the catalogue that stands in the title in place of
#           the character U+2297, a circle with a cross
#   none    why this check can have no picture: "An alarm is a sound."
#   chart   what the chart of the picture has. It is also the text for a
#           reader who does not see the picture
#   why     for a check that fails: what the test expects, and what it got
#   must    what must be there, a list of objects:
#             name    the thing, in words
#             sign    its name in the catalogue, such as ISODGR01
#             line    or the color of a line, such as CHBLK
#             note    a detail, such as "Group 34050"
#             wrong   for a check that fails: 1 when tile57 fails on this one,
#                     0 when a person saw that this one is right
#   not     what must not be there, the same objects
#   read    who read the words of `must` and `not` beside the picture, and
#           when: "Faye, 2026-12-23". Without it the page leaves them out
#   ship    what the ship has set: [["Safety contour", "10 m"], ...]
#   rule    the rule in one or two sentences, for a sailor who never read a
#           text of the IHO. Without it the page has the words of rules.txt
#   needs   what must be in this chart: "9 of the 24 dangers must have the
#           sign."
#   case    what is different in this case of a table, such as "9 m", and
#   cases   the title above the list of all cases
#
#   when    the result for which a person wrote the next four: pass, fail,
#           or purpose. With another result the page leaves them out, so no
#           page says "All are right" beside a failure
#   draws   what tile57 draws: "All 24 dangers are right."
#   picture a picture that shows more than the one of the run: {"src":
#           "img/NAME.webp", "size": [1440, 620], "note": "..."}
#   rings   a ring for each thing: [[x, y, width, "right"], ...], in percent
#           of the picture, with "right" or "wrong", and then a text for a
#           label. With a fifth number the ring has this height
#   list    each thing in a table: {"title": "...", "rows": [[...], ...]}.
#           The first row has the heads
#
#   order   for a check of the order: [["With the radar on", "over the
#           radar picture"], ...]
#
# The result of a check never comes from looks.json. When the run says that
# a check passes, each thing of `must` is there. A pass that did not look at
# each value (`partly`) marks no thing. When it fails and a thing has
# `wrong` 1, each thing gets its mark, and the wrong ones stand first. A
# thing with no `wrong` gets "Not known": the run gives one result for the
# whole check, so the page does not guess. With no `wrong` 1, the page
# marks none.

namespace eval page {
    variable signs
    variable signdir [file join $root vendor S-101_Portrayal-Catalogue PortrayalCatalog Symbols]
    variable lookKeys {says sign none chart why must not ship order read rule needs case cases when draws picture rings list}
    variable wantKeys {name sign line note wrong}
    variable shotSize {width="960" height="720"}
}

# ---- The words -----------------------------------------------------------

# looks.json as a dict of IDs, with each text checked. KNOWN has the IDs of
# the run. An ID that is not there goes to `staleLooks`.
proc page::loadLooks {known} {
    variable home
    variable lookKeys
    variable wantKeys
    variable staleLooks {}
    set d [parse [read [file join $home conformance looks.json]]]
    if {[Get $d format] ne "1"} {error "looks.json: the format is not 1"}
    set out [dict get $d checks]
    dict for {id look} $out {
        if {![dict exists $known $id]} {lappend staleLooks $id}
        dict for {k v} $look {
            if {$k ni $lookKeys} {error "looks.json: $id has the key \"$k\": must be [join $lookKeys {, }]"}
            if {$k in {says sign none chart why read rule needs case cases draws}} {clean $v}
            if {$k in {ship order}} {
                foreach row $v {
                    if {[llength $row] != 2} {error "looks.json: $id: a row of $k needs two texts"}
                    foreach t $row {clean $t}
                }
            }
        }
        loadShown $id $look
        foreach w [concat [Get $look must] [Get $look not]] {
            dict for {k v} $w {
                if {$k ni $wantKeys} {error "looks.json: $id: a thing has the key \"$k\": must be [join $wantKeys {, }]"}
                clean $v
            }
            if {[Get $w wrong 0] ni {0 1}} {error "looks.json: $id: \"wrong\" must be 0 or 1"}
            if {[Get $w name] eq ""} {error "looks.json: $id: a thing has no name"}
        }
    }
    return $out
}

# The words that belong to one result: `when` and its four keys.
proc page::loadShown {id look} {
    variable home
    set some [lmap k {draws picture rings list} {if {![dict exists $look $k]} continue; set k}]
    if {[llength $some] && [Get $look when] ni {pass fail purpose}} {error "looks.json: $id: \"when\" must be pass, fail, or purpose, because the check has [join $some {, }]"}
    if {[dict exists $look picture]} {
        set p [dict get $look picture]
        if {![regexp {^img/[a-z0-9-]+\.webp$} [Get $p src]] || [llength [Get $p size]] != 2} {error "looks.json: $id: a picture needs \"src\", such as img/NAME.webp, and \"size\""}
        clean [Get $p note]
    }
    foreach ring [Get $look rings] {
        lassign $ring x y w is label h
        foreach n [list $x $y $w {*}[expr {$h eq "" ? {} : [list $h]}]] {if {![string is double -strict $n]} {error "looks.json: $id: a ring needs numbers: $ring"}}
        if {$is ni {right wrong}} {error "looks.json: $id: a ring must be right or wrong, not \"$is\""}
        clean $label
    }
    if {[dict exists $look list]} {
        set rows [Get [dict get $look list] rows]
        clean [dict get $look list title]
        foreach row $rows {
            if {[llength $row] != [llength [lindex $rows 0]]} {error "looks.json: $id: each row of the list needs [llength [lindex $rows 0]] texts"}
            foreach t $row {clean $t}
        }
    }
}

# A number and its unit stay on one line.
proc page::t {s} {return [regsub -all {(\d) (m|mm|cm|km|s|kn)\M} [h $s] "\\1\u00a0\\2"]}

# ---- The signs -----------------------------------------------------------

# The file of the catalogue as an <svg> for the page, or an error. The
# colors are the classes of signs.css.
proc page::sign {name} {
    variable signs
    variable signdir
    if {![info exists signs($name)]} {
        set file [file join $signdir $name.svg]
        if {![regexp {^[A-Z][A-Z0-9]+$} $name] || ![file exists $file]} {
            error "the catalogue has no sign \"$name\" (git submodule update --init vendor/S-101_Portrayal-Catalogue)"
        }
        set svg [read $file]
        if {![regexp {<svg[^>]*\sviewBox="([^"]*)"[^>]*>(.*)</svg>} $svg -> box body]} {error "no viewBox in the sign $name"}
        foreach tag {title desc metadata} {regsub -all "<$tag\\M.*?</$tag>" $body {} body}
        regsub -all {<[a-z]+[^>]*class="[^"]*\mlayout\M[^"]*"[^>]*/>} $body {} body
        regsub -all {\s+} $body { } body
        lassign [split [regsub -all {[ ,]+} [string trim $box] { }]] - - w h
        # At most 6.5 px for each millimeter, so that a digit stays small.
        set k [expr {min(6.5, 52.0 / max($w, $h))}]
        set signs($name) "<svg viewBox=\"$box\" width=\"[format %.1f [expr {$w * $k}]]\" height=\"[format %.1f [expr {$h * $k}]]\" fill-rule=\"evenodd\" aria-hidden=\"true\">[string trim $body]</svg>"
    }
    return $signs($name)
}
proc page::line {color} {
    if {![regexp {^[A-Z][A-Z0-9]{4}$} $color]} {error "looks.json: \"$color\" is no color of the catalogue"}
    return "<svg viewBox=\"0 0 52 16\" width=\"52\" height=\"16\" aria-hidden=\"true\"><path d=\"M2 8H50\" class=\"s$color\" stroke-width=\"3\" fill=\"none\"/></svg>"
}
# The colors of the day of the catalogue, only for the signs of these pages.
proc page::signsCss {} {
    variable signdir
    set out "/* Made by tools/spec-page.tcl from the S-101 Portrayal Catalogue. */"
    foreach l [split [read [file join $signdir daySvgStyle.css]] \n] {
        if {[regexp {^\.(sl|f0|[sf][A-Z][A-Z0-9]{4})\s*(\{[^\}]*\})} $l -> class body]} {append out "\n.sign .$class $body"}
    }
    return $out
}

# ---- One page ------------------------------------------------------------

# "It is there" is a claim, so it needs a full pass, or a person who looked.
# RESULT is the one of the check, or `weak` for a pass that did not look at
# each value. A weak pass marks no thing. SOME is 1 when a thing of this
# check is marked as wrong: then each other thing needs its own mark, or the
# page looks as if it denies what the picture shows.
proc page::Want {w must result some} {
    set right [expr {$must ? "It is there" : "It is not there"}]
    set state ""
    if {$result eq "pass"} {
        set state [Said pass $right]
    } elseif {$result in {fail open error purpose} && $some} {
        switch -- [Get $w wrong] {
            1 {set state [Said $result [expr {$must ? "It is missing" : "It is there, and must not be"}]]}
            0 {set state [Said pass $right]}
            default {set state [Said untested "Not known"]}
        }
    }
    set sign ""
    if {[dict exists $w sign]} {set sign [sign [dict get $w sign]]} elseif {[dict exists $w line]} {set sign [line [dict get $w line]]}
    set out "<div class=\"want[expr {$must ? "" : " not"}][expr {$sign eq "" ? " words-only" : ""}]\">"
    if {$sign ne ""} {append out "<span class=\"sign\">$sign</span>"}
    append out "<div><p>[t [dict get $w name]]</p>$state"
    if {[Get $w note] ne ""} {append out "<small>[t [dict get $w note]]</small>"}
    return "$out</div></div>"
}
# Is a thing of the list THINGS marked as wrong?
proc page::Wrong {things} {
    foreach w $things {if {[Get $w wrong 0] == 1} {return 1}}
    return 0
}
# The part of a page for the list THINGS: the wrong ones first.
proc page::Wants {head things must result some} {
    set order {}
    foreach first {1 0} {
        foreach w $things {if {([Get $w wrong 0] == 1) == $first} {lappend order $w}}
    }
    return "<h2>$head</h2>[join [lmap w $order {Want $w $must $result $some}] ""]"
}
proc page::Said {result text} {
    variable words
    return "<span class=\"st $result\"><span aria-hidden=\"true\">[lindex [dict get $words $result] 1]</span> $text</span>"
}
proc page::Rows {rows} {return [join [lmap r $rows {lassign $r a b; string cat "<dt>[t $a]</dt><dd>[t $b]</dd>"}] ""]}
proc page::Facts {args} {return [join [lmap {a b} $args {string cat "<dt>$a</dt><dd>$b</dd>"}] \n]}
proc page::Shot {id result alt level} {
    variable shotSize
    set ring [expr {$level eq "data" ? "" : {<span class="ring" style="left:50%;top:50%;width:16%"></span>}}]
    return "<span class=\"pic $result\"><img src=\"../shots/$id.webp\" alt=\"[t $alt]\" $shotSize loading=\"lazy\">$ring</span>"
}
# The large picture of the page. With no rings from a person, one ring shows
# the middle, where the test looks. It is green for a pass. It is red only
# for a fault of tile57: a red ring says that the drawing is wrong. A STATE
# of "none" gives no ring, for a check that does not look at the drawing.
proc page::Large {src size alt rings state} {
    lassign $size w h
    set out ""
    set wrong 0
    foreach ring $rings {
        lassign $ring x y width is label high
        set shape [expr {$high eq "" ? "" : ";height:$high%;aspect-ratio:auto"}]
        append out "<span class=\"ring $is\" style=\"left:$x%;top:$y%;width:$width%$shape\"></span>"
        if {$label ne ""} {append out "<span class=\"tag\" style=\"left:$x%;top:$y%\">[t $label]</span>"}
        if {$is eq "wrong"} {set wrong 1}
    }
    if {![llength $rings] && $state ne "none"} {set out "<span class=\"ring $state\" style=\"left:50%;top:50%;width:16%\"></span>"}
    # A wide picture with many things moves to the side on a phone.
    set wide [expr {$w > 1.5 * $h ? " wide" : ""}]
    set key ""
    if {[llength $rings]} {
        set key "<ul class=\"key\"><li><span class=\"ring right\"></span>Right</li>[expr {$wrong ? "<li><span class=\"ring wrong\"></span>Wrong</li>" : ""}]</ul>"
    }
    return "<div class=\"map$wide\"[expr {$wide eq "" ? "" : " tabindex=\"0\" role=\"group\" aria-label=\"The chart\""}]><span class=\"pic\"><img src=\"../$src\" alt=\"[t $alt]\" width=\"$w\" height=\"$h\">$out</span></div>$key"
}
# The first words of the page: one of six results.
proc page::Verdict {c cause} {
    variable words
    set kind [Kind [dict get $c result] $cause]
    if {$kind eq "apart"} {set kind untested}
    set text [lindex [dict get $words $kind] 0]
    if {[Get $c partly 0]} {append text ", but not each value was checked"}
    return [Said $kind $text]
}
proc page::fullTitle {c} {
    return [dict get $c title][expr {[dict exists $c rows] ? ", case [dict get $c row] of [dict get $c rows]" : ""}]
}
proc page::says {c looks} {
    set id [dict get $c id]
    if {[dict exists $looks $id says]} {return [dict get $looks $id says]}
    return [fullTitle $c]
}
proc page::clauseOf {r} {return [string trim "[dict get $r spec] [dict get $r part], [dict get $r clause]"]}

# Why a check has no picture.
proc page::NoPicture {c look spec} {
    if {[dict get $c result] eq "untested"} {
        return [list "This check did not run" [dict get {
            data      "The test data of this check was not on the computer of the run."
            unwritten "This check is a placeholder. It is not written yet."
            level     "The test program cannot ask tile57 this question."
            other     "The check did not run."
        } [dict get $c why]]]
    }
    if {[dict get $c result] eq "apart"} {
        return {"This suite does not run this check" "Most checks of this group ask for a part of the display system of a ship, such as a route, the radar, or a button of the screen."}
    }
    if {[dict exists $look none]} {return [list "This check has no picture" [t [dict get $look none]]]}
    if {[dict exists $look order]} {
        return {"This check has no picture" "It asks tile57 in which order it draws, and does not look at a finished chart."}
    }
    if {[Get $c level] eq "data"} {
        return {"This check has no picture" "It looks at the data that tile57 keeps from the chart, before tile57 draws it."}
    }
    if {$spec in {S-58 S-64 S-164}} {
        return {"This check has no picture" "It uses an official test chart of the IHO, and we do not show these charts."}
    }
    return {"This check has no picture yet" "It looks at the symbols, lines, colors, and texts that tile57 selects for one place of a chart."}
}

# The same fault, or the same rule, on a real chart.
proc page::Real {c rule cause fails good} {
    set result [dict get $c result]
    if {$cause ne ""} {
        foreach g [dict get $fails groups] {
            foreach p [dict get $g causes] {
                if {[dict get $p id] ne [dict get $cause id] || [dict exists $p done]} continue
                return "<h2>The same fault on a real chart</h2>\n<p>[t [dict get $p look]]</p>\n<div class=\"pair\">[RealShot $p fail "What tile57 draws now" [dict get $p before] [dict get $p alt_before]][RealShot $p pass "What it must draw (with the fix)" [dict get $p after] [dict get $p alt_after]]</div>\n[Place $p]"
            }
        }
        return ""
    }
    if {$result ne "pass"} {return ""}
    set key "[dict get $rule spec] [dict get $rule clause]"
    foreach p [dict get $good pictures] {
        if {$key ni [dict get $p rules]} continue
        set shots [join [lmap s [dict get $p shots] {RealShot $p pass [dict get $s caption] [dict get $s src] [dict get $s alt]}] ""]
        return "<h2>The same rule on a real chart</h2>\n<p>[t [dict get $p draws]]</p>\n<div class=\"pair\">$shots</div>\n[Place $p]"
    }
    return ""
}
proc page::RealShot {p result caption src alt} {
    lassign [dict get $p size] w h
    set rings [join [lmap r [dict get $p rings] {
        lassign $r x y d
        string cat "<span class=\"ring\" style=\"left:$x%;top:$y%;width:$d%\"></span>"
    }] ""]
    return "<figure class=\"$result\"><figcaption>[Said $result [t $caption]]</figcaption><div class=\"pic\"><a href=\"../$src\"><img src=\"../$src\" alt=\"[t $alt]\" width=\"$w\" height=\"$h\" loading=\"lazy\"></a>$rings</div></figure>"
}
proc page::Place {p} {
    return "<p>This is a real chart and not the test: NOAA [h [dict get $p cell]], 1:[num [dict get $p scale]], [t [dict get $p place]]. [t [dict get $p setting]] Not for navigation. <a href=\"../pictures.html#[dict get $p id]\">More about this picture</a></p>"
}

# The page of the check at INDEX. S has what each page shares.
proc page::checkPage {sv index} {
    upvar 1 $sv s
    variable signdir
    set c [lindex $s(checks) $index]
    set id [dict get $c id]
    set r [lindex $s(rules) [dict get $c rule]]
    set look [Get $s(looks) $id]
    set result [dict get $c result]
    set cause ""
    if {[dict exists $c cause]} {set cause [lindex $s(causes) [dict get $c cause]]}
    set title [says $c $s(looks)]
    set heading [t $title]
    if {[dict exists $look sign]} {set heading [string map [list \u2297 "<span class=\"sign\" role=\"img\" aria-label=\"[h [dict get $look sign]]\">[sign [dict get $look sign]]</span>"] $heading]}
    set shot [dict exists $s(shots) $id]
    set peers [dict get $s(byRule) [dict get $c rule]]

    # What a person wrote for another result is not true for this one.
    if {[Get $look when $result] ne $result} {
        foreach k {draws picture rings list} {dict unset look $k}
    }
    set kind [expr {$cause eq "" ? "" : [dict get $cause kind]}]
    set face [shown $c $s(causes)]

    # The picture, or why there is none.
    set chart [Get $look chart "The chart of this check."]
    if {[dict exists $look picture]} {
        set p [dict get $look picture]
        set left "<figure>[Large [dict get $p src] [dict get $p size] $chart [Get $look rings] ""]<figcaption><p>[t $chart]</p>[expr {[Get $p note] eq "" ? "" : "<small>[t [dict get $p note]]</small>"}]</figcaption></figure>"
    } elseif {$shot} {
        set state [expr {$result eq "pass" ? "right" : $kind eq "fault" ? "wrong" : ""}]
        set tell [expr {[llength [Get $look rings]] ? "" : " The ring shows where the test looks."}]
        if {[Get $c level] eq "data"} {
            # The drawing can be wrong in a check of the data that passes.
            set state none
            set tell " This check reads the data. It does not look at this picture."
        }
        set left "<figure>[Large shots/$id.webp {960 720} $chart [Get $look rings] $state]<figcaption><p>[t $chart]</p><small>Test chart of tile57, drawn by tile57.$tell</small></figcaption></figure>"
    } else {
        lassign [NoPicture $c $look [dict get $r spec]] head text
        set left "<div class=\"none\"><h2>$head</h2><p>$text</p>"
        if {[Get $look chart] ne ""} {append left "<p><b>The chart of this check.</b> [t [dict get $look chart]]</p>"}
        if {[dict exists $look order]} {append left "<dl>[Rows [dict get $look order]]</dl>"}
        append left "</div>"
    }

    # What must be here, and what tile57 draws.
    set seen [expr {[Get $c partly 0] ? "weak" : $face}]
    set right ""
    # A program made these words from the test, and some name the wrong thing.
    # So the page has them only when a person read them beside the picture.
    set must {}
    set not {}
    if {[dict exists $look read]} {
        set must [Get $look must]
        set not [Get $look not]
    }
    if {[dict exists $look needs]} {
        append right "<section class=\"two\"><div><h2>What must be here</h2><p>[t [dict get $look needs]]</p></div>"
        if {[dict exists $look draws]} {append right "<div><h2>What tile57 [expr {$shot || [dict exists $look picture] ? "draws" : "does"}]</h2><p class=\"$face\">[t [dict get $look draws]]</p></div>"}
        append right "</section>"
    } elseif {[llength $must] || [llength $not]} {
        set some [expr {[Wrong $must] || [Wrong $not]}]
        set parts {}
        if {[llength $must]} {lappend parts [Wants "This must be there" $must 1 $seen $some]}
        if {[llength $not]} {lappend parts [Wants "This must <em>not</em> be there" $not 0 $seen $some]}
        # What is wrong stands first, also when it is only in the second part.
        if {[Wrong $not] && ![Wrong $must]} {set parts [lreverse $parts]}
        append right "<section class=\"two\">[join [lmap p $parts {string cat "<div>$p</div>"}] ""]</section>"
    }

    # Each thing of the picture in a table.
    set list ""
    if {[dict exists $look list]} {
        set rows [dict get $look list rows]
        set head [join [lmap x [lindex $rows 0] {string cat "<th scope=\"col\">[t $x]</th>"}] ""]
        set list "<details class=\"about\"><summary>[t [dict get $look list title]]</summary><div class=\"each\"><table><tr>$head</tr>[join [lmap row [lrange $rows 1 end] {
            string cat "<tr>[join [lmap x $row {string cat "<td>[t $x]</td>"}] ""]</tr>"
        }] ""]</table></div></details>"
    }

    # Why it fails. The words are the ones of the cause.
    set why ""
    if {$result in {fail purpose}} {
        if {$cause eq ""} {
            set why "<p>The cause of this failure is not written yet.</p>"
        } else {
            set why "<p><b>[dict get {purpose "What tile57 does." setup "The mistake is in our test, and we have to repair it." fault "What goes wrong." open "What goes wrong."} $kind]</b> [t [dict get $cause text]] [dict get {
                fault "This is a fault of tile57." setup ""
                open "It is not decided if tile57 is wrong." purpose ""} $kind]</p>"
            if {[dict get $cause risk] ne ""} {append why "<p><b>Why it matters.</b> [t [dict get $cause risk]]</p>"}
        }
        if {[Get $look why] ne ""} {append why "<p><b>What the test saw.</b> [t [dict get $look why]]</p>"}
        set why "<div class=\"why $face\">$why</div>"
    } elseif {[Get $c partly 0]} {
        set why "<div class=\"why untested\"><p>The test program could not check each value, so this pass is weak.</p></div>"
    }

    # The cases of one table: a short list with what is different in each.
    set cases ""
    set row {}
    if {[dict exists $look case]} {
        foreach i $peers {
            set p [lindex $s(checks) $i]
            if {[dict get $p title] ne [dict get $c title] || ![dict exists $s(looks) [dict get $p id] case]} continue
            lappend row $i
            append cases "<li><a href=\"[dict get $p id].html\"[expr {$i == $index ? { aria-current="page"} : ""}]>[t [dict get $s(looks) [dict get $p id] case]] <b class=\"st [shown $p $s(causes)]\">[dict get {pass passed fail failed open "not decided yet" error "test error" purpose different untested "not tested" apart "not tested"} [shown $p $s(causes)]]</b></a></li>"
        }
        set cases "<h2>[t [Get $look cases "The other cases"]]</h2>\n<ul class=\"cases\">$cases</ul>"
        set peers [lmap i $peers {if {$i in $row && $i != $index} continue; set i}]
    }

    # The other checks of the rule: the nearest three with a
    # picture, and then the nearest twelve in a list.
    set near [lsort -integer -index 1 [lmap i $peers {
        if {$i == $index || ![dict exists $s(shots) [dict get [lindex $s(checks) $i] id]]} continue
        list $i [expr {abs($i - $index)}]
    }]]
    set shown [lmap p [lrange $near 0 2] {lindex $p 0}]
    set places ""
    if {[llength $shown]} {
        if {$shot && ![dict exists $look picture]} {lappend shown $index}
        foreach i [lsort -integer $shown] {
            set p [lindex $s(checks) $i]
            set pid [dict get $p id]
            set here [expr {$i == $index}]
            append places "<li[expr {$here ? { aria-current="true"} : ""}]><a href=\"$pid.html\">[Shot $pid [dict get $p result] "" [Get $p level]][mark [shown $p $s(causes)]]<b>[t [says $p $s(looks)]]</b>[expr {$here ? "<small>This check</small>" : ""}]</a></li>\n"
        }
        set places "<h2>The same rule in other places</h2>\n<ul class=\"places\">\n$places</ul>"
    }
    set rest [lmap i $peers {if {$i == $index || $i in $shown} continue; set i}]
    set others ""
    if {[llength $rest]} {
        set all "../checks.html?rule=[dict get $r id]"
        # A failure tells more than a pass. The list keeps the order of the
        # suite, so the cases of a table stand in their order.
        set rows [lmap i $rest {list $i [expr {[lsearch {fail open error purpose untested apart pass} [shown [lindex $s(checks) $i] $s(causes)]] * 100000 + abs($i - $index)}]}]
        foreach e [lsort -integer -index 1 [lmap e [lrange [lsort -integer -index 1 $rows] 0 11] {
            lassign $e i weight
            list $i [expr {$weight / 100000 * 100000 + $i}]
        }]] {
            set p [lindex $s(checks) [lindex $e 0]]
            append others "<li><span>[mark [shown $p $s(causes)]]</span><a href=\"[dict get $p id].html\">[t [says $p $s(looks)]]</a></li>\n"
        }
        set others "<h2>Other checks of this rule</h2>\n<ul class=\"rows\">\n$others</ul>"
        if {[llength $rest] > 12} {append others "\n<p><a href=\"$all\">All [many [llength [dict get $s(byRule) [dict get $c rule]]] check] of this rule</a></p>"}
    }

    # The details.
    set past [join [lmap e [Get $c history [list [list 0 $result]]] {
        lassign $e i res
        set run [lindex $s(runs) $i]
        # The cause is for the result of the last run, and not for an old one.
        if {$res eq $result} {set res $face}
        string cat "<li>[mark $res] since the run of [day [dict get $run date]], commit [string range [dict get $run tile57 commit] 0 9]</li>"
    }] ""]
    set run [lindex $s(runs) end]
    set sha [dict get $run tile57 commit]
    set facts {}
    if {$title ne [fullTitle $c]} {lappend facts "Title in the suite" [t [fullTitle $c]]}
    lappend facts Clause "<a href=\"../checks.html?rule=[dict get $r id]\">[h [clauseOf $r]]</a>: [t [dict get $r name]]"
    lappend facts Subject "<a href=\"../checks.html?subject=[dict get $r subject]\">[h [lindex [dict get $s(subjects) [dict get $r subject]] 0]]</a>"
    if {$cause ne "" && [dict get $s(byCause) [dict get $c cause]] > 1} {
        lappend facts "Same cause" "<a href=\"../checks.html?cause=[dict get $cause id]\">[many [dict get $s(byCause) [dict get $c cause]] check]</a>"
    }
    if {[dict exists $look ship]} {lappend facts "What the ship has set" "<ul class=\"past\">[join [lmap e [dict get $look ship] {string cat "<li>[t [lindex $e 0]]: [t [lindex $e 1]]</li>"}] ""]</ul>"}
    lappend facts "Looks at" [dict get {pixels "The finished picture" data "The data that tile57 keeps" portrayal "The symbols, lines, colors, and texts that tile57 selects"} [Get $c level portrayal]]
    lappend facts History "<ul class=\"past\">$past</ul>"
    lappend facts Run "[day [dict get $run date]], tile57 <a href=\"https://github.com/beetlebugorg/tile57/commit/$sha\"><code>[string range $sha 0 9]</code></a>, test suite <code>[string range [dict get $run suite commit] 0 9]</code>"
    lappend facts ID "<code>$id</code>. The suite is private. A person who has it finds the test with <code>tclsh tools/spec-page.tcl find $id REPORT</code>."

    set social ""
    if {$shot} {set social "<meta property=\"og:image\" content=\"https://beetlebug.org/tile57/conformance/shots/$id.webp\">"}
    lassign [dict get $s(words) $face] word
    return [string map [list \
        "{{top}}" $s(top) "{{head}}" $heading "{{title}}" [t $title] "{{word}}" [string trim $word \"] "{{social}}" $social "{{verdict}}" [Verdict $c $cause] \
        "{{clause}}" [h [clauseOf $r]] "{{rule}}" [h [dict get $r id]] "{{asks}}" "<p class=\"lead\">[t [Get $look rule [dict get $r asks]]]</p>" \
        "{{left}}" $left "{{right}}" $right "{{list}}" $list "{{cases}}" $cases "{{why}}" $why "{{places}}" $places "{{real}}" [Real $c $r $cause $s(fails) $s(good)] \
        "{{others}}" $others "{{facts}}" [Facts {*}$facts]] $s(template)]
}

# ---- The verb ------------------------------------------------------------

# What the pages share, from the files of DIR.
proc page::shared {dir sv} {
    variable home
    variable words
    upvar 1 $sv s
    set d [parse [read [file join $dir results.json]]]
    foreach k {runs rules causes checks} {set s($k) [dict get $d $k]}
    set s(fails) [parse [read [file join $dir failures.json]]]
    set s(good) [parse [read [file join $dir successes.json]]]
    set s(subjects) [Subjects]
    set s(words) $words
    set known {}
    set s(byRule) {}
    set s(byCause) {}
    set i 0
    foreach c $s(checks) {
        dict set known [dict get $c id] $i
        dict lappend s(byRule) [dict get $c rule] $i
        if {[dict exists $c cause]} {dict incr s(byCause) [dict get $c cause]}
        incr i
    }
    set s(known) $known
    set s(looks) [loadLooks $known]
    set s(shots) {}
    foreach f [glob -nocomplain -directory [file join $dir shots] -tails *.webp] {dict set s(shots) [file rootname $f] 1}
    # The pages are one folder down.
    set top [string trimright [Top [lindex $s(runs) end]] \n]
    foreach n {index pictures checks tests} {
        set top [string map [list "{{at-$n}}" [expr {$n eq "checks" ? { aria-current="true"} : ""}]] $top]
    }
    regsub -all {href="(?!#|https?:)} $top {href="../} top
    set s(top) $top
    set s(template) [string trimright [read [file join $home conformance check.html]] \n]
}

proc page::checks {dir args} {
    variable staleLooks
    shared $dir s
    set list {}
    foreach id $args {
        if {![dict exists $s(known) $id]} {error "no check has the ID $id"}
        lappend list [dict get $s(known) $id]
    }
    if {![llength $args]} {for {set i 0} {$i < [llength $s(checks)]} {incr i} {lappend list $i}}
    set out [file join $dir check]
    file mkdir $out
    write [file join $out signs.css] [signsCss]
    foreach i $list {write [file join $out [dict get [lindex $s(checks) $i] id].html] [checkPage s $i]}
    set have [llength [lmap id [dict keys $s(shots)] {if {![dict exists $s(known) $id]} continue; set id}]]
    set text "spec-page: [llength $list] pages of checks. $have checks have a picture, and [expr {[dict size $s(looks)] - [llength $staleLooks]}] have words"
    if {[llength $staleLooks]} {append text "\nlooks.json has words for no check of the run: [join $staleLooks {, }]"}
    return $text
}
