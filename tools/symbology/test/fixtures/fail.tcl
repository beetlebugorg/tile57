# Run by host.test.tcl in a second process: one test passes and one fails,
# so the run exits with 1.
test fail-1 {a test that passes} -body {expr {1 + 1}} -result 2
test fail-2 {a test that fails} -body {expr {1 + 1}} -result 3
