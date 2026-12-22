# The tests of app/text.tcl.

test text-describe-comma {
    equal [symbology::text describe {buoy,can,paper}] {buoy, can, paper}
}

test text-describe-keeps-space {
    equal [symbology::text describe {buoy, can,  paper}] {buoy, can,  paper}
}

test text-describe-end-comma {
    equal [symbology::text describe {buoy,}] {buoy,}
}

test text-describe-other-text {
    equal [symbology::text describe {Light (sector), red;green}] {Light (sector), red;green}
    equal [symbology::text describe {}] {}
}

test text-describe-newline {
    equal [symbology::text describe "a,\nb"] "a,\nb"
}

test text-variant {
    equal [symbology::text variant simplified] {simplified symbols}
    equal [symbology::text variant plain] {plain boundaries}
    equal [symbology::text variant full] {full light lines}
    equal [symbology::text variant base] {}
    equal [symbology::text variant other] other
}
