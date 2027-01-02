# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# The test of tools/spec-page.tcl. It gives the tool a report with each
# private field, and an unknown field, and looks for each private value in
# the output. Then it checks the results, the history, and the numbers of
# the pages. The names and the values are not from the spec suite.
#
#   tclsh tools/spec/test/spec-page-test.tcl

set root [file normalize [file join [file dirname [info script]] .. .. ..]]
source [file join $root tools spec-page.tcl]

set bad 0
proc is {what got want} {
    if {$got eq $want} return
    puts "FAIL $what: got \"$got\", want \"$want\""
    incr ::bad
}

set close [file tempfile tmp]
close $close
file delete $tmp
file mkdir $tmp
set dir [file join $tmp out]
file mkdir $dir

proc entry {title status args} {
    set d [dict create file "\"SECRETFILE.tcl\"" suite {"S-101PC"} clause {"RULE01"} title [page::quote $title] \
        status "\"$status\"" message {"SECRETMESSAGE at SECRETLINE"} id [page::quote SECRETID-$title] area {"SECRETAREA"} \
        level {"portrayal"} source {["SECRETSOURCE"]} requires {["SECRETREQ"]} cell {"SECRETCELL.000"} \
        at {[-76.123456, 38.654321]} scale 98765 mariner {{"SECRETSETTING": 7}} ms 1.25 unchecked {[]} \
        later {{"code": "SECRETCODE"}}]
    dict for {k v} $args {dict set d $k $v}
    return "{[join [lmap {k v} $d {string cat "\"$k\": $v"}] ,]}"
}
proc report {args} {
    page::write [file join $::tmp report.json] "{\"results\": \[[join $args ,]\], \"suites\": {\"S-101PC\": {\"SECRETSUITE\": 1}}, \"failed\": 1, \"SECRETTOP\": 1}"
}
proc make {args} {
    list [catch {page::make [file join $::tmp report.json] $::dir -commit HEAD -suite 0123abc -date 2026-01-02 {*}$args} out] $out
}
proc put {name text} {page::write [file join $::tmp conformance $name] $text}
proc notes {text} {put notes.json $text}
proc results {} {page::parse [page::read [file join $::dir results.json]]}

# The texts of the test, with the templates of the page.
file mkdir [file join $tmp conformance]
foreach f {top index pictures checks tests check} {file copy [file join $root tools conformance $f.html] [file join $tmp conformance]}
set page::home $tmp
put rules.txt "== S-101 | Portrayal Catalogue |\nRULE01 | dangers | Rocks | A rock shows.\n== S-52 | Presentation Library | PresLib.\n13.2 | depths | Depths | A depth shows.\n13.2.1 | depths | Areas | An area shows."
put apart.txt "S-101PC | RULE01 | Another\nS-101PC | RULE01 | A weak pass"
put causes.txt "safety rock |\npurpose keep | S-52 13.2 | A title | The rule | tile57 keeps it. | A reason"
notes "{}"
put looks.json {{"format": 1, "checks": {}}}
set cause {{"id": "rock", "title": "No rock", "risk": "Danger.", "look": "A rock.", "reasons": ["Fault of tile57: a rock is missing."], "found": "", "cell": "US5XX1XX", "scale": 12000, "place": "A bay", "setting": "None.", "rule": "R", "fix": "F", "size": [960, 720], "rings": [[1, 2, 3]], "before": "img/a.webp", "alt_before": "A", "after": "img/b.webp", "alt_after": "B"}}
set weir {{"id": "weir", "title": "A repaired weir", "reasons": ["Fault of tile57: a weir is a rock."], "why": "No picture."}}
page::write [file join $dir failures.json] "{\"format\": 1, \"before\": \"abc\", \"fixed\": \"No.\", \"groups\": \[{\"title\": \"G\", \"causes\": \[$cause\]}\], \"bare\": \[$weir\], \"other\": \[\]}"
page::write [file join $dir successes.json] {{"format": 1, "engine": "0123456", "pictures": [{"id": "good", "subject": "dangers", "title": "A <rock>", "asks": "A", "draws": "D", "place": "P", "setting": "S", "cell": "US5XX1XX", "scale": 12000, "rules": ["S-101 RULE01"], "size": [960, 720], "rings": [], "shots": [{"src": "img/c.webp", "caption": "C", "alt": "X"}]}]}}

# ---- no private text -----------------------------------------------------
set first [list [entry "A \"quoted\" title" pass] \
    [entry "A weak pass" pass unchecked {["SECRETUNCHECKED"]}] \
    [entry "A table (depth=SECRETROW1, level=2)" fail] \
    [entry "A table (depth=SECRETROW2, level=3)" pass] \
    [entry "No data" skip message {"needs SECRETPATH/x"}] [entry "No level" na message {"the adapter does not answer SECRETLEVEL"}] \
    [entry "Not written" skip message {"placeholder: SECRETPLAN"}] [entry "Another" skip] \
    [entry "On purpose" fail] [entry "In a picture" pass level {"pixels"}]]
report {*}$first
notes {{"S-101PC | RULE01 | A table, case 1 of 2": "Fault of tile57: a rock is missing.", "S-101PC | RULE01 | On purpose": "On purpose: keep"}}
is "make" [make] {0 {spec-page: 10 checks, pass 4 fail 1 purpose 1 untested 3 apart 1 partly 1}}
foreach f {results.json index.html pictures.html checks.html} {
    set text [page::read [file join $dir $f]]
    foreach word {SECRET 76.123 38.654 98765 "\"mariner\"" "\"message\"" unchecked "\"source\"" "\"requires\"" "\"later\""} {
        is "$f has no $word" [string first $word $text] -1
    }
}

# ---- the data ------------------------------------------------------------
set d [results]
set c [dict get $d checks]
is "the title" [dict get [lindex $c 0] title] "A \"quoted\" title"
is "the weak pass" [dict get [lindex $c 1] partly] 1
is "the row" [dict remove [lindex $c 2] id] {rule 0 title {A table} result fail cause 1 row 1 rows 2}
is "the reasons" [lmap r [lrange $c 4 7] {list [dict get $r result] [page::Get $r why]}] {{untested data} {untested level} {untested unwritten} {apart {}}}
is "the decision" [dict get [lindex $c 8] result] purpose
is "the level" [dict get [lindex $c 9] level] pixels
is "the cause" [lrange [lindex [dict get $d causes] 1] 0 5] {id rock kind fault title {No rock}}
is "no history in the first run" [llength [lsearch -all $c *history*]] 0
is "the suite" [dict get [lindex [dict get $d runs] 0] suite commit] 0123abc
set id [dict get [lindex $c 2] id]
is "find" [string match "*SECRETROW1*" [page::find $id [file join $tmp report.json]]] 1

# ---- the pages -----------------------------------------------------------
set text [page::read [file join $dir index.html]]
foreach s {"<b>4 of 9</b> checks passed, and 2 did not pass. 1 of them failed. In the other 1, tile57 is <a href=\"#purpose\">different from the rule on purpose</a>: <b>A title.</b> A reason. 3 did not run." "checks.html?result=apart" "checks.html?subject=dangers&amp;result=fail" "pictures.html#rock" "1 check looks at the finished picture"} {
    is "the summary has $s" [expr {[string first $s $text] >= 0}] 1
}
# The three ways to look add up to the number in the title of the page.
set text [page::read [file join $dir tests.html]]
set ways [lmap {- n} [regexp -all -inline {([0-9,]+) tests(?:\.| so far)} $text] {string map {, ""} $n}]
is "the three ways to look" [list [llength $ways] [tcl::mathop::+ {*}$ways]] {3 9}
is "the title of the page" [regexp {<h1>9 questions} $text] 1
is "the commit of what is right" [regexp {/commit/0123456"><code>0123456<} [page::read [file join $dir pictures.html]]] 1
foreach f {index.html pictures.html checks.html tests.html} {
    is "$f says the day and the commit of the run" [string match "*Checked on January  2, 2026, with tile57 commit <a href=\"https://*" [page::read [file join $dir $f]]] 1
}
is "a repaired fault is not on the page of the pictures" [string match "*A repaired weir*" [page::read [file join $dir pictures.html]]] 0
is "a title is text" [expr {[string first "A &lt;rock&gt;" [page::read [file join $dir pictures.html]]] >= 0}] 1
page::write [file join $dir index.html] [string map {"4 of 9" "9 of 9"} [string trimright $text \n]]
is "check finds a number that a person typed" [catch {page::check $dir}] 1

# ---- a second run: the same IDs, and the history -------------------------
report [entry "A table (depth=SECRETROW1, level=2)" pass] [entry "A weak pass" pass] [entry "New" pass]
is "the second run" [make -date 2026-01-03] [list 0 "spec-page: 3 checks, pass 3 fail 0 purpose 0 untested 0 apart 0 partly 0\nnotes of notes.json that are for no check of the report: 2"]
is "a run where all pass says so" [string match "*<b>3 of 3</b> checks passed. None failed.</p>*" [page::read [file join $dir index.html]]] 1
proc waits {} {string match "*<b>5 newer checks are not on these pages yet, and 2 of them fail.</b>*" [page::read [file join $::dir index.html]]}
is "nothing waits" [waits] 0
make -date 2026-01-03 -waiting {5 2}
is "the page says what the run leaves out" [waits] 1
is "and the files agree" [catch {page::check $dir}] 0
is "more failures than checks" [lindex [make -date 2026-01-03 -waiting {2 5}] 0] 1
make -date 2026-01-03
is "a run with all checks says nothing" [waits] 0
set d [results]
set c [dict get $d checks]
is "the ID stays" [dict get [lindex $c 0] id] $id
is "the change" [dict get [lindex $c 0] history] {{0 fail} {1 pass}}
is "no change" [dict exists [lindex $c 1] history] 0
is "a new check" [dict get [lindex $c 2] history] {{1 pass}}
is "a failure that is fixed is not on the summary" [string first pictures.html#rock [lindex [split [page::read [file join $dir index.html]] \n] 40]] -1
set again [page::read [file join $dir results.json]]
make -date 2026-01-03
is "the same run again changes nothing" [page::read [file join $dir results.json]] $again

# ---- a cause with a fix --------------------------------------------------
set file [file join $dir failures.json]
set before [page::read $file]
page::write $file [string map {{"fix": "F",} {"fix": "F", "done": ["abc1234"],}} $before]
make -date 2026-01-03
set html [page::read [file join $dir pictures.html]]
is "it is in the part of the fixed ones" [regexp {id="fixed".*id="rock".*id="wrong"} $html] 1
is "with its commit" [regexp {commit/abc1234} $html] 1
is "and the picture of today is the one with the fix" [regexp {What it draws now</figcaption>} $html] 1
is "and not on the summary" [string first pictures.html#rock [page::read [file join $dir index.html]]] -1
page::write $file $before
make -date 2026-01-03

# ---- the page of each check ----------------------------------------------
report {*}$first
notes {{"S-101PC | RULE01 | A table, case 1 of 2": "Fault of tile57: a rock is missing.", "S-101PC | RULE01 | On purpose": "On purpose: keep"}}
make -date 2026-01-04
foreach c [dict get [results] checks] {dict set ids "[dict get $c title][page::Get $c row]" [dict get $c id]}
set fails [dict get $ids "A table1"]
set passes [dict get $ids "A table2"]
set page::signdir [file join $tmp signs]
file mkdir $page::signdir
page::write [file join $page::signdir ROCK01.svg] {<svg width="7mm" viewBox="-2 -2 4 4"><title>T</title><metadata><a:b>META</a:b></metadata><rect class="svgBox layout" x="1"/><path d="M0 0" class="sl sCHBLK"/></svg>}
page::write [file join $page::signdir daySvgStyle.css] ".layout {display:none}\n.sCHBLK {stroke:#000000}"
set thing {{"name": "The <rock> at 5 m", "sign": "ROCK01", "note": "Group 1", "wrong": 1}}
set look "\"must\": \[$thing, {\"name\": \"A line\", \"line\": \"CHBLK\"}\], \"not\": \[{\"name\": \"A buoy\"}\], \"ship\": \[\[\"Depth\", \"10 m\"\]\]"
put looks.json "{\"format\": 1, \"checks\": {\"$fails\": {\"says\": \"In plain words\", \"why\": \"The test expects a rock. It got none.\", \"read\": \"Test, 2026-01-04\", $look}, \"$passes\": {\"why\": \"An old sentence\", \"read\": \"Test, 2026-01-04\", $look}, \"[dict get $ids "A weak pass"]\": {\"read\": \"Test, 2026-01-04\", $look}, \"00000000\": {}}}"
file mkdir [file join $dir shots]
foreach id [list $passes [dict get $ids "A weak pass"]] {page::write [file join $dir shots $id.webp] x}
is "checks" [page::checks $dir] "spec-page: 10 pages of checks. 2 checks have a picture, and 3 have words\nlooks.json has words for no check of the run: 00000000"
is "a page for each check" [llength [glob -directory [file join $dir check] *.html]] 10
proc html {title} {page::read [file join $::dir check [dict get $::ids $title].html]}
proc has {what text yes no} {
    foreach s $yes {is "$what has $s" [expr {[string first $s $text] >= 0}] 1}
    foreach s $no {is "$what has no $s" [expr {[string first $s $text] >= 0}] 0}
}
foreach f [glob -directory [file join $dir check] *.html] {has $f [page::read $f] {"Checked on January  4, 2026"} {SECRET 76.123 98765 \{\{ META svgBox}}
has "the failure" [html "A table1"] [list "<h1>In plain words</h1>" "The &lt;rock&gt; at 5\u00a0m" "It is missing" "A rock is missing." "<b>What the test saw.</b> The test expects a rock. It got none." "Danger." \
    "The same fault on a real chart" "This check has no picture</h2>" {class="sCHBLK"} "../shots/$passes.webp" "$passes.html"] {"It is there<" "It is not there"}
has "the pass" [html "A table2"] {"<h1>A table, case 2 of 2</h1>" "It is there</span>" "It is not there</span>" {aria-current="true"><a} og:image} {"It is missing" "What goes wrong" "An old sentence"}
has "a weak pass" [html "A weak pass"] {"The &lt;rock&gt;" "this pass is weak"} {"It is there" "It is not there"}
# Words that nobody read beside the picture are not on the page.
set unread [page::read [file join $page::home conformance looks.json]]
put looks.json "{\"format\": 1, \"checks\": {\"$passes\": {\"must\": \[{\"name\": \"a word nobody read\"}\]}}}"
page::checks $dir $passes
has "unread words" [html "A table2"] {{<p class="lead">A rock shows.</p>}} {"a word nobody read" "It is there" "This must be there"}
put looks.json $unread
# Each thing of a failure has its own mark, and the wrong ones stand first.
proc want {args} {return "{[join [lmap {k v} $args {string cat "\"$k\": " [expr {$k eq "wrong" ? $v : "\"$v\""}]}] ", "]}"}
proc marks {must not} {
    put looks.json "{\"format\": 1, \"checks\": {\"$::fails\": {\"read\": \"Test, 2026-01-04\", \"must\": \[[join $must ,]\], \"not\": \[[join $not ,]\]}}}"
    page::checks $::dir $::fails
    set html [html "A table1"]
    return [lmap {- a b} [regexp -all -inline {<h2>This must (be|<em>not)|<p>(thing [^<]*)</p>(?:<span class="st[^>]*><span[^>]*>[^<]*</span> [^<]*)?} $html] {expr {$b eq "" ? $a : $b}}]
}
proc said {name} {expr {[regexp "<p>$name</p><span class=\"st (\[a-z]+)\"><span\[^>]*>\[^<]*</span> (\[^<]*)</span>" [html "A table1"] - c text] ? "$c: $text" : "none"}}
is "the missing thing is first" [marks [list [want name "thing a" wrong 0] [want name "thing b"] [want name "thing c" wrong 1]] [list [want name "thing d" wrong 0]]] {be {thing c} {thing a} {thing b} <em>not {thing d}}
is "the missing thing" [said "thing c"] "fail: It is missing"
is "the thing that is there" [said "thing a"] "pass: It is there"
is "a thing that nobody looked at" [said "thing b"] "untested: Not known"
is "the thing that is rightly not there" [said "thing d"] "pass: It is not there"
is "a fault in the second part comes first" [marks [list [want name "thing a" wrong 0]] [list [want name "thing b" wrong 1]]] {<em>not {thing b} be {thing a}}
is "the thing that must not be there" [said "thing b"] "fail: It is there, and must not be"
marks [list [want name "thing a" wrong 0] [want name "thing b"]] {}
is "with no wrong thing there is no mark" [list [said "thing a"] [said "thing b"]] {none none}
has "a check with no words" [html "On purpose"] {{<p class="lead">A rock shows.</p>} "What tile57 does."} {"This must be there"}
# The words of a person: the rule, what must be here, and what tile57 draws.
set told {{"when": "WHEN", "says": "Which rock gets \u2297?", "sign": "ROCK01", "rule": "The plain rule.", "needs": "2 rocks.", "case": "9 m", "cases": "Other ships", "draws": "Both are right.", "picture": {"src": "img/a.webp", "size": [1440, 620], "note": "Our chart."}, "rings": [[10, 20, 4, "right"], [30, 40, 5, "wrong", "No sign here", 7]], "list": {"title": "Each rock", "rows": [["Rock", "Sign"], ["Big", "Yes"]]}}}
proc told {id when} {
    put looks.json [string map [list ID $id TOLD [string map [list WHEN $when] $::told]] {{"format": 1, "checks": {"ID": TOLD}}}]
    page::checks $::dir $id
}
told $passes pass
has "the words of a person" [html "A table2"] {"<h1>Which rock gets <span class=\"sign\"" "The plain rule." "2 rocks." "Both are right." "../img/a.webp" "Our chart." "Each rock" "<td>Big</td>" "Other ships" "9\u00a0m <b" "</span> Passed</span>"
    {class="ring right" style="left:10%;top:20%;width:4%"} {class="ring wrong" style="left:30%;top:40%;width:5%;height:7%;aspect-ratio:auto"} "No sign here"} {"A rock shows."}
told $passes fail
has "words for another result" [html "A table2"] {"The plain rule." "2 rocks."} {"Both are right." "../img/a.webp" "Each rock" "No sign here"}
# The ring of a picture of the run is green for a pass.
put looks.json {{"format": 1, "checks": {}}}
page::checks $dir
has "the ring of a pass" [html "A table2"] {{class="ring right"}} {}
# A check of the data does not look at the drawing, so no ring says that the
# drawing is right.
set kept [page::read [file join $dir results.json]]
page::write [file join $dir results.json] [regsub "\"id\": ?\"$passes\"" $kept "&, \"level\": \"data\""]
page::checks $dir
has "a check of the data" [html "A table2"] {"This check reads the data. It does not look at this picture."} {{class="ring right"} "The ring shows"}
page::write [file join $dir results.json] $kept
page::checks $dir
put looks.json "{\"format\": 1, \"checks\": {\"$fails\": {\"none\": \"An alarm is a sound.\"}}}"
page::checks $dir $fails
has "why there is no picture" [html "A table1"] {"This check has no picture</h2>" "An alarm is a sound."} {"no picture yet"}
has "a fault" [html "A table1"] {"</span> Failed</span>"} {}
foreach {kind text} {fault "fail\">*Failed</span>" setup "error\">*Test error</span>" open "open\">*Failed, not decided yet</span>"} {
    is "the first words, $kind" [string match "*$text*" [page::Verdict {result fail} [dict create kind $kind]]] 1
}
is "the first words with no cause" [string match "*Failed, not decided yet*" [page::Verdict {result fail} ""]] 1
is "the first words of a weak pass" [string match "*not each value*" [page::Verdict {result pass partly 1} ""]] 1
has "a check with no data" [html "No data"] {"This check did not run" "The test data of this check"} {}
has "the colors" [page::read [file join $dir check signs.css]] {".sign .sCHBLK {stroke:#000000}"} {layout}
is "an unknown ID" [catch {page::checks $dir 12345678}] 1
foreach {what entry} {"a wrong key" {"title": "x"} "a private text" {"says": "In US5XX1XX"} "a private reason" {"why": "In US5XX1XX"} "a private value" {"ship": [["Depth", "x=5"]]} "half a row" {"ship": [["Depth"]]} "no name" {"must": [{"sign": "ROCK01"}]} "a wrong value of wrong" {"must": [{"name": "x", "wrong": 2}]} "draws with no result" {"draws": "x"} "a ring with no verdict" {"when": "pass", "rings": [[1, 2, 3, "x"]]} "a ring with a word" {"when": "pass", "rings": [["a", 2, 3, "right"]]} "a picture of another place" {"when": "pass", "picture": {"src": "../x.webp", "size": [1, 1]}} "a short row" {"when": "pass", "list": {"title": "x", "rows": [["a", "b"], ["c"]]}}} {
    put looks.json "{\"format\": 1, \"checks\": {\"$passes\": {$entry}}}"
    is "$what in looks.json" [catch {page::check $dir}] 1
}
put looks.json "{\"format\": 1, \"checks\": {\"$passes\": {\"read\": \"Test, 2026-01-04\", \"must\": \[{\"name\": \"x\", \"sign\": \"NOSIGN01\"}\]}}}"
is "a sign that is not in the catalogue" [catch {page::checks $dir}] 1
put looks.json {{"format": 1, "checks": {}}}

# ---- the rules -----------------------------------------------------------
set parts [page::loadRules]
set page::missing {}
is "a named part" [page::rule $parts S-52 PresLib.13.2.1] {S-52 {Presentation Library} 13.2.1 depths Areas {An area shows.}}
is "a shorter clause" [lrange [page::rule $parts S-52 13.2.4b] 0 4] {S-52 {Presentation Library} 13.2.4b depths Depths}
is "13.21 is not 13.2" [lindex [page::rule $parts S-52 13.21] 4] {Clause 13.21}

# ---- what stops the tool -------------------------------------------------
foreach t {"The chart US5XX1XX" "The file a.000" "At -76.123456" "In cells/x" "See x.tcl" "With depth=2 here" "At 38 N"} {
    report [entry $t pass]
    is "the title \"$t\"" [lindex [make] 0] 1
}
report [entry "A case" fail]
notes {{"S-101PC | RULE01 | A case": "The chart US5XX1XX is wrong."}}
is "a private note" [lindex [make] 0] 1
notes {{"S-101PC | RULE01 | A case": "On purpose: nothing"}}
notes {{"S-101PC | RULE01 | A case (depth=2)": "Text."}}
is "a note with an input value" [lindex [make] 0] 1
notes {{"S-101PC | RULE01 | A case": "On purpose: nothing"}}
is "a decision that is not written" [lindex [make] 0] 1
notes "{}"
is "a failure with no note" [make] [list 0 "spec-page: 1 checks, pass 0 fail 1 purpose 0 untested 0 apart 0 partly 0\nfailed checks with no note in notes.json: 1"]
set text [string trimright [page::read [file join $dir results.json]] \n]
page::write [file join $dir results.json] [string map {{"result"} {"message": "x", "result"}} $text]
is "check finds a private key" [catch {page::check $dir}] 1

file delete -force $tmp
if {$bad} {puts "$bad failed"; exit 1}
puts ok
