# The tests of app/search.tcl.

set ::unit::symbols {
    {id BOYCAN11 desc {can buoy, paper chart}}
    {id BOYCON01 desc {conical buoy}}
    {id LIGHTS11 desc {light flare, red}}
    {id TOPMAR02 desc {topmark for a buoy}}
    {id ACHARE02 desc {anchorage area}}
}
set ::unit::colours {
    {token DEPDW desc {deep water}       hex #c9edff rgb {201 237 255}}
    {token DEPVS desc {very shallow}     hex #73b6ef rgb {115 182 239}}
    {token CHBLK desc {black}            hex #000000 rgb {0 0 0}}
    {token LANDA desc {land, for depdw}  hex #bfbe8f rgb {191 190 143}}
}

proc unit::find {q} {symbology::search match colour $q $::unit::colours}

test search-id-substring {
    equal [symbology::search match symbol BOY $::unit::symbols] {BOYCAN11 BOYCON01}
}

test search-id-no-case {
    equal [symbology::search match symbol lights $::unit::symbols] {LIGHTS11}
}

test search-id-before-description {
    # "can" is in the ID BOYCAN11. "mark" is in an ID and in a description.
    equal [symbology::search match symbol can $::unit::symbols] {BOYCAN11}
    set items {{id ZZZ desc {a mark}} {id MARK01 desc {x}}}
    equal [symbology::search match symbol mark $items] {MARK01 ZZZ}
}

test search-prefix-before-substring {
    set items {{id XBOY desc {}} {id BOYX desc {}} {id BOY desc {}}}
    equal [symbology::search match symbol boy $items] {BOY BOYX XBOY}
}

test search-description {
    equal [symbology::search match symbol conical $::unit::symbols] {BOYCON01}
    equal [symbology::search match symbol {flare, red} $::unit::symbols] {LIGHTS11}
}

test search-description-key {
    equal [symbology::search match symbol anchor {{id A description {anchor}}}] {A}
}

test search-empty-query {
    equal [symbology::search match symbol {} $::unit::symbols] {BOYCAN11 BOYCON01 LIGHTS11 TOPMAR02 ACHARE02}
    equal [symbology::search match symbol {  } $::unit::symbols] {BOYCAN11 BOYCON01 LIGHTS11 TOPMAR02 ACHARE02}
}

test search-no-match {
    equal [symbology::search match symbol xyz $::unit::symbols] {}
}

test search-colour-token {
    equal [unit::find depdw] {DEPDW LANDA}
}

test search-colour-hex {
    equal [unit::find #c9edff] {DEPDW}
    equal [unit::find c9edff] {DEPDW}
    equal [unit::find C9EDFF] {DEPDW}
}

test search-colour-hex-part {
    equal [unit::find #c9] {DEPDW}
    equal [unit::find c9] {}
}

test search-colour-rgb {
    equal [unit::find 201,237,255] {DEPDW}
    equal [unit::find {201 237 255}] {DEPDW}
    equal [unit::find {201, 237, 255}] {DEPDW}
    equal [unit::find {rgb(201,237,255)}] {DEPDW}
    equal [unit::find {0 0 0}] {CHBLK}
    equal [unit::find {300 0 0}] {}
}

test search-colour-rgb-from-hex {
    equal [symbology::search match colours {201 237 255} {{token DEPDW hex #C9EDFF}}] {DEPDW}
}

test search-colour-id-before-description {
    # LANDA has "depdw" in its description only.
    set r [unit::find depdw]
    check {[lsearch $r DEPDW] < [lsearch $r LANDA]}
}

test search-near {
    set ids {ACHARE02 BOYCAN01 BOYCAN10 BOYCAR01 BOYLAT13 BCNCAR01}
    equal [symbology::search near BOYCANXX $ids] {BOYCAN01 BOYCAN10 BOYCAR01} "the longest common start first"
    equal [symbology::search near boycan1 $ids 1] {BOYCAN10} "no regard to case"
    equal [symbology::search near NOPE $ids] {} "no common start"
    equal [symbology::search near "" $ids] {} "an empty ID"
}
