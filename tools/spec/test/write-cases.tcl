# The cases of the test of the hook spec::_write: each case writes a small
# chart from a cell description (JSON) and builds it. They read the DSL
# from the suite. Run them with the tile57 adapter:
#
#   zig build spec -- --suite DIR tools/spec/test/write-cases.tcl
#
# All cases pass.

set ::desc {{"description":1,"name":"TS5BUOY1","scale":12000,"features":[{"id":"d1","class":"DEPARE","prim":"area","geometry":[[[-76.5,38.9],[-76.48,38.9],[-76.48,38.92],[-76.5,38.9]]],"attrs":{"DRVAL1":"3","DRVAL2":"5"}},{"id":"b7","class":"BOYLAT","prim":"point","geometry":[[-76.49,38.905]],"attrs":{"BOYSHP":"2","COLOUR":"4","CATLAM":"2"}},{"id":"t7","class":"TOPMAR","prim":"point","geometry":[[-76.49,38.905]],"attrs":{"TOPSHP":"2","COLOUR":"4"}},{"id":"c1","class":"DEPCNT","prim":"line","geometry":[[-76.5,38.9],[-76.48,38.9]],"attrs":{"VALDCO":"5"}},{"id":"s1","class":"SOUNDG","prim":"soundings","geometry":[[-76.49,38.91,4.2]],"attrs":{}}],"relations":[{"master":"b7","slave":"t7"}]}}

# A position inside the depth area d1, away from the buoy.
set ::in_d1 {-76.483 38.905}

spec TEST write "A written buoy has its class and its attributes" \
    -level data -requires {ids} \
    -setup { adapter::build [spec::_write $::desc] } {
    set ids [features -class BOYLAT -where {BOYSHP 2 COLOUR 4 CATLAM 2}]
    assert {[llength $ids] == 1} "buoys: $ids"
    assert {[llength [features -class TOPMAR -where {TOPSHP 2}]] == 1}
    assert {[llength [features -class SOUNDG]] == 1}
}

spec TEST write "A written depth area shows a fill" \
    -setup { adapter::build [spec::_write $::desc] } {
    set fills [pick [display -at $::in_d1 -scale 12000] kind fill class DEPARE]
    assert {[llength $fills] == 1} "fills: $fills"
}

spec TEST write "The same description gives the same path" -level data {
    set a [spec::_write $::desc]
    set b [spec::_write $::desc]
    assert {$a eq $b} "$a, then $b"
    assert {[lindex [split $a /] end] eq "TS5BUOY1.000"} $a
    set c [spec::_write [string map {TS5BUOY1 TS5BUOY2} $::desc]]
    assert {$c ne $a} "$c, then $a"
}

spec TEST write "A description with an unknown class gives an error that starts with cell:" -level data {
    set bad [string map {BOYLAT NOSUCH} $::desc]
    assert {[catch {adapter::build [spec::_write $bad]} msg]} "no error"
    assert {[string match "cell: *" $msg]} $msg
    assert {[string match "*b7*NOSUCH*" $msg]} $msg
}
