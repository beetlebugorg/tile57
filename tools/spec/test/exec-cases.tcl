# The cases of the test of the exec adapter. They read the DSL from the
# suite. The cell US5MD1MC.000 is a sample chart of the repository.
# Run them with the fake adapter program:
#
#   zig build spec -- --adapter "exec:tclsh tools/spec/test/fake-adapter.tcl" \
#       --build tools/spec/test/fake-build.sh --suite DIR \
#       --cells bindings/go/testdata tools/spec/test/exec-cases.tcl
#
# The first three cases and the case "no tile57" pass. The last case needs the question ids, which
# the fake adapter does not answer, so it is n/a.

spec TEST display "The display items come back from the adapter program" \
    -setup { cell US5MD1MC.000 } {
    set items [display -at {-76.47 38.95} -scale 12000]
    assert {[shows $items kind fill color DEPMS class DEPARE]} "items: $items"
    assert {[shows $items kind symbol id BOYCAN11 priority 24]} "items: $items"
}

spec TEST mariner "The mariner settings go to the adapter program" \
    -setup {
        cell US5MD1MC.000
        mariner {SimplifiedSymbols true SafetyContour 10}
    } {
    assert {[shows [display -at {-76.47 38.95} -scale 12000] kind symbol id BOYLAT23]}
}

spec TEST data "The data of a feature comes back as dicts" \
    -level data -setup { cell US5MD1MC.000 } {
    set f [lindex [data -at {-76.47 38.95} -scale 12000] 0]
    assert {[dict get $f class] eq "BOYLAT"}
    assert {[dict get $f attrs COLOUR] eq "4"}
    assert {[dict get $f attrs SCAMIN] == 29999}
}

spec TEST ids "A case that needs the features by ID" \
    -requires ids -setup { cell US5MD1MC.000 } {
    assert {[llength [features -class BOYLAT]] > 0}
}

spec TEST notile57 "A run of another adapter has no tile57:: commands" {
    assert {[info commands ::tile57::*] eq ""} "commands: [info commands ::tile57::*]"
}
