# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# The test of tools/check-pictures.tcl. It makes small WebP files, packs
# them, and gets them back from a local archive, with no network. Then it
# gives the tool each file and each list that it must not accept.
#
#   tclsh tools/spec/test/check-pictures-test.tcl

set root [file dirname [file dirname [file dirname [file dirname [file normalize [info script]]]]]]
source [file join $root tools check-pictures.tcl]
set tool [file join $root tools check-pictures.tcl]
close [file tempfile tmp]
file delete $tmp
file mkdir $tmp/site $tmp/in $tmp/out
set bad 0
proc is {name got want} {
    if {$got eq $want} return
    puts "FAIL $name\n  got:  $got\n  want: $want"
    incr ::bad
}
proc like {name got want} {is $name [expr {[string match $want $got] ? "ok" : $got}] ok}

# A WebP file of W x H with no loss. The bytes after the size are not a
# real picture: the tool reads only the header.
proc part {id data} {return [binary format a4iua* $id [string length $data] $data][string repeat \0 [expr {[string length $data] & 1}]]}
proc riff {body} {return [binary format a4iua4a* RIFF [expr {[string length $body] + 4}] WEBP $body]}
proc picture {w h text} {return [riff [part VP8L [binary format H2iua* 2f [expr {($w - 1) | (($h - 1) << 14)}] $text]]]}
proc lossy {w h text} {return [riff [part "VP8 " [binary format x3H6susua* 9d012a $w $h $text]]]}

set commit [string repeat ab 20]
set brace "\}"
proc results {{sha ""}} {
    if {$sha eq ""} {set sha $::commit}
    pictures::spit $::tmp/site/results.json "\{\"format\": 2, \"runs\": \[{\"date\": \"2026-01-01\", \"tile57\": {\"version\": \"v1\", \"commit\": \"[string repeat 0 40]\"}, \"suite\": {\"commit\": \"[string repeat 1 40]\"}}, {\"date\": \"2026-01-02\", \"tile57\": {\"version\": \"v1\", \"commit\": \"$sha\"}, \"suite\": {\"commit\": \"[string repeat 1 40]\"}}\], \"checks\": \[
{\"id\": \"00000001\", \"rule\": 0, \"title\": \"One, with a $::brace and a \\\"quote\\\"\", \"result\": \"pass\"},
{\"id\": \"00000002\", \"rule\": 0, \"title\": \"Two\", \"result\": \"fail\", \"history\": \[\[0, \"pass\"\], \[1, \"fail\"\]\]},
{\"id\": \"00000003\", \"rule\": 1, \"title\": \"Three\", \"result\": \"pass\"},
{\"id\": \"00000004\", \"rule\": 1, \"title\": \"Four\", \"result\": \"pass\"}
\]\}
" 0
}
proc run {args} {
    set code [catch {exec [info nameofexecutable] $::tool {*}$args -site $::tmp/site 2>@1} out]
    return [list $code [lindex [split $out \n] 0]]
}
proc in {files} {
    foreach f [glob -nocomplain -directory $::tmp/in *] {file delete $f}
    dict for {n d} $files {pictures::spit $::tmp/in/$n $d}
}
proc pack {} {
    foreach f [glob -nocomplain -directory $::tmp/out *] {file delete $f}
    set got [run pack $::tmp/in -commit $::commit -out $::tmp/out]
    set ::tar [lindex [glob -nocomplain -directory $::tmp/out *.tar] 0]
    return $got
}

# ---- What works ----------------------------------------------------------
results
is "no pictures" [run check] {0 {check-pictures: no pictures}}
is "fetch with no list" [run fetch] {0 {check-pictures: no pictures}}
set a [picture 640 480 "one picture"]
set b [lossy 640 480 "another picture"]
in [list 00000001.webp $a 00000002.webp $b 00000003.webp $a]
like "pack" [pack] {0 {check-pictures: 3 checks, 2 pictures, * bytes}}
is "check" [run check] {0 {check-pictures: 3 of 4 checks have a picture}}
set of [pictures::byCheck [pictures::parse [pictures::slurp $tmp/site/pictures.txt 0]]]
is "equal pictures are one" [expr {[dict get $of 00000001] eq [dict get $of 00000003] && [dict get $of 00000001] ne [dict get $of 00000002]}] 1
file mkdir $tmp/site/shots
pictures::spit $tmp/site/shots/00000004.webp old
like "fetch" [run fetch -from $tar] {0 {check-pictures: the pictures of 3 checks in *}}
is "the files" [lsort [glob -tails -directory $tmp/site/shots *]] {00000001.webp 00000002.webp 00000003.webp}
is "the bytes" [list [expr {[pictures::slurp $tmp/site/shots/00000002.webp] eq $b}] [expr {[pictures::slurp $tmp/site/shots/00000003.webp] eq $a}]] {1 1}
if {[auto_execok tar] ne "" && $tcl_platform(platform) ne "windows"} {
    is "tar reads the archive" [llength [exec tar tf $tar]] 2
}
set first [pictures::slurp $tar]
after 1100
pack
is "the same pictures give the same archive" [expr {[pictures::slurp $tar] eq $first}] 1

# ---- What stops check ----------------------------------------------------
proc broken {name file from to want} {
    set keep [pictures::slurp $::tmp/site/$file 0]
    set new [regsub -- $from $keep $to]
    is "$name changes the file" [expr {$new ne $keep}] 1
    pictures::spit $::tmp/site/$file $new 0
    like $name [run check] [list 1 $want]
    pictures::spit $::tmp/site/$file $keep 0
}
broken "a check that is not there" pictures.txt "00000003" "0000000f" {*0000000f, and results.json*}
broken "two pictures of a check" pictures.txt "00000002" "00000001" {*two pictures for the check 00000001}
broken "a run with no new pictures" results.json "$commit" [string repeat cd 20] {*make them again*}
broken "a line that is not one" pictures.txt "size 640" "size x" {*the line*}

# ---- A check that loses its picture --------------------------------------
set whole [pictures::slurp $tmp/site/pictures.txt 0]
in [list 00000001.webp $a]
like "a lost picture" [pack] {1 {*2 checks had a picture and have none now: 00000002 00000003*}}
like "a lost picture that is right" [run pack $tmp/in -commit $commit -out $tmp/out -lost ok] {0 *}
is "the list names it" [dict get [pictures::parse [pictures::slurp $tmp/site/pictures.txt 0]] lost] {00000002 00000003}
is "check with lost pictures" [run check] {0 {check-pictures: 1 of 4 checks have a picture}}
like "it stays lost" [pack] {1 {*2 checks had a picture*}}
in [list 00000001.webp $a 00000002.webp $b 00000003.webp $a]
like "the pictures are back" [pack] {0 *}
is "the list is the first one again" [pictures::slurp $tmp/site/pictures.txt 0] $whole
# The list of the base is in a repository of its own.
file mkdir $tmp/repo/tools $tmp/repo/docs/static
file copy $tool $tmp/repo/tools
file copy $tmp/site $tmp/repo/docs/static/conformance
proc git {args} {exec git -C $::tmp/repo -c user.name=t -c user.email=t@example.com {*}$args}
proc land {} {
    set code [catch {exec [info nameofexecutable] $::tmp/repo/tools/check-pictures.tcl check -base base 2>@1} out]
    return [list $code [lindex [split $out \n] 0]]
}
git init -q
git add -A
git commit -q -m base
git tag base
is "a land with the same list" [land] {0 {check-pictures: 3 of 4 checks have a picture}}
set list $tmp/repo/docs/static/conformance/pictures.txt
set keep [pictures::slurp $list 0]
pictures::spit $list [string map {" 00000003" ""} $keep] 0
like "a land that loses a picture" [land] {1 {*1 checks lost their picture, and pictures.txt does not say so: 00000003}}
file delete $list
like "a land with no list" [land] {1 {*pictures.txt is on base and not here, and the last run is the same}}
set results $tmp/repo/docs/static/conformance/results.json
set keep [pictures::slurp $results 0]
pictures::spit $results [string map [list $commit [string repeat 9 40]] $keep] 0
is "a new run with no pictures" [land] {0 {check-pictures: no pictures}}
pictures::spit $results $keep 0

# ---- What stops fetch ----------------------------------------------------
pictures::spit $tmp/other.tar [string replace $first 600 600 X]
like "another hash" [run fetch -from $tmp/other.tar] {1 {*another hash*}}
foreach {name change} {
    "a name with a path" {string replace $first 0 20 ../../0123456789.webp}
    "a link" {string replace $first 156 156 2}
    "a time" {string replace $first 136 146 14700000000}
    "a cut archive" {string range $first 0 700}
    "text after the end" {string cat $first private}
} {is $name [catch {pictures::untar [eval $change]}] 1}

# ---- What stops pack -----------------------------------------------------
set exif [part EXIF "the name of a chart"]
set good [part VP8L [string range $a 20 end]]
file delete $tmp/site/pictures.txt
foreach {name files want} [list \
    "a name with no ID" [list US5XX1XX.webp $a] {*is not ID.webp} \
    "a script" [list 00000001.webp $a case.tcl x] {*is not ID.webp} \
    "a check that is not there" [list 0000000f.webp $a] {*no check 0000000f} \
    "a file that is no picture" [list 00000001.webp "a chart"] {*not a WebP picture} \
    "EXIF" [list 00000001.webp [riff $good$exif]] {*the part "EXIF"} \
    "the flag of XMP" [list 00000001.webp [riff [part VP8X [binary format cx9 4]]$good]] {*a color profile, EXIF, XMP*} \
    "bytes after the end" [list 00000001.webp ${a}US5XX1XX] {*bytes after its end*} \
    "two sizes" [list 00000001.webp $a 00000002.webp [picture 640 481 x]] {*has the size 640x481*} \
    "a shape that the page does not have" [list 00000001.webp [picture 640 400 x]] {*4 to 3} \
    "a large picture" [list 00000001.webp [picture 1600 1200 x]] {*at most 1000*} \
    "no file" {} {*has no file} \
] {
    in $files
    like $name [pack] [list 1 $want]
}
in [list 00000001.webp $a]
like "another commit" [run pack $tmp/in -commit [string repeat 9 40] -out $tmp/out] {1 {*the last run*}}

file delete -force $tmp
if {$bad} {puts "$bad failed"; exit 1}
puts ok
