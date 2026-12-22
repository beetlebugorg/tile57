# A fake adapter program for the test of the exec adapter. It answers the
# verbs of the contract (ADAPTER.md of the suite) from fixed data, one JSON
# line for each request.
# It answers the levels data and portrayal, and not the question ids.
#
#   tclsh tools/spec/test/fake-adapter.tcl ?MODE?
#
# MODE makes the program break the contract, for the tests of the runner:
#
#   contract2  the handshake gives contract 2
#   mute       the program gives no response to display
#   exit       the program exits at display

lassign $argv mode
set out ""
set mariner ""
fconfigure stdout -buffering line
while {[gets stdin line] >= 0} {
    if {![regexp {"verb":"([a-z]+)"} $line -> verb]} {
        puts {{"error": "no verb"}}
        continue
    }
    switch -- $verb {
        levels {
            if {$mode eq "contract2"} {
                puts {{"contract": 2, "levels": ["data", "portrayal"]}}
            } else {
                puts {{"levels": ["data", "portrayal"]}}
            }
        }
        reset { set out ""; set mariner ""; puts {{}} }
        build {
            # The build program writes built.txt in the output folder.
            if {![regexp {"out":"([^"]+)"} $line -> out] || ![file exists [file join $out built.txt]]} {
                puts {{"error": "no build output"}}
            } else {
                set mariner [expr {[string match {*"SimplifiedSymbols":true*} $line] ? "simplified" : "paper"}]
                puts {{}}
            }
        }
        display {
            if {$mode eq "mute"} continue
            if {$mode eq "exit"} { exit 0 }
            if {$out eq ""} { puts {{"error": "no cell"}}; continue }
            set sym [expr {$mariner eq "simplified" ? "BOYLAT23" : "BOYCAN11"}]
            puts [format {{"items": [{"kind": "fill", "id": "", "color": "DEPMS", "viewingGroup": "13030", "priority": "3", "plane": "UnderRadar", "class": "DEPARE"}, {"kind": "symbol", "id": "%s", "color": "", "viewingGroup": "27010", "priority": "24", "plane": "OverRadar", "class": "BOYLAT"}]}} $sym]
        }
        data {
            puts {{"items": [{"class": "BOYLAT", "prim": "point", "attrs": {"BOYSHP": "2", "COLOUR": "4", "SCAMIN": 29999}}]}}
        }
        default { puts [format {{"error": "the verb %s is not answered"}} $verb] }
    }
}
