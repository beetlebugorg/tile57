# The plugin of the tile57 docs site for Flight Manual (site.fm).
#
# The hook pages adds the page demo/: the wasm chartplotter of demo-app/ in
# a frame. The docs workflow builds the engine as wasm and puts the app in
# docs/static/demo-app/. Same origin, so drag and drop, the worker, and
# WebGPU work inside the frame, and allowfullscreen lets its full screen
# button work. The hook also adds the page catalogue/: the symbol catalogue
# of docs/static/catalogue-app/, on the same wasm engine. The page symbology/
# links to the ztk app of tools/symbology/, in docs/static/symbology-app/,
# which needs more width than a page of the docs has.

proc pages {list} {
    set body {<h1>Live demo</h1>
<p><b>Not for navigation.</b> The chart can show a wrong depth color and leave out a danger. Read <a href="../limitations/">Known limitations</a>.</p>
<p>A chartplotter in your browser: tile57, compiled to WebAssembly, bakes S-57 charts and renders S-52 views, with no server. Open it <a href="../demo-app/">in its own tab</a>.</p>
<iframe src="../demo-app/" title="tile57 wasm chartplotter" allowfullscreen style="display:block;width:100%;height:calc(100vh - 140px);min-height:480px;border:1px solid var(--line)"></iframe>
}
    lappend list [dict create src "" page demo/ group "" label "Live demo" menu 0 body $body \
        description "A chartplotter running in your browser: tile57 compiled to WebAssembly bakes S-57 charts and renders S-52 views, with no server."]
    set body {<h1>Symbol catalogue</h1>
<p>Every symbol, line style, area fill pattern, and colour of the S-101 portrayal catalogue. tile57, compiled to WebAssembly, draws each item in your browser with the code of the chart views. Open it <a href="../catalogue-app/">in its own tab</a>.</p>
<iframe src="../catalogue-app/" title="tile57 symbol catalogue" style="display:block;width:100%;height:calc(100vh - 140px);min-height:480px;border:1px solid var(--line)"></iframe>
}
    lappend list [dict create src "" page catalogue/ group "" label "Symbol catalogue" menu 0 body $body \
        description "The symbols, line styles, area fill patterns, and colours of the S-101 portrayal catalogue, drawn live by tile57 in WebAssembly."]
    set body {<h1>Symbology</h1>
<p>Browse the symbols, line styles, area fill patterns, and colours of the S-101 portrayal catalogue. In the Lab, set the attributes of a chart feature and see how tile57 draws it.</p>
<p><a href="../symbology-app/">Open the symbology app</a> or go to <a href="../symbology-app/#lab/LIGHTS">the Lab</a>. The app needs a wide window.</p>
}
    lappend list [dict create src "" page symbology/ group "" label "Symbology" menu 0 body $body \
        description "The S-101 symbols of tile57, and a Lab that draws a chart feature from its attributes, in your browser."]
    return $list
}

# The old site made the anchor of a heading with the rule of GitHub: each
# space is a "-", so "Metadata + extraction" is metadata--extraction. Flight
# Manual joins the two "-" (metadata-extraction). The hook html puts an
# empty element with the anchor of the rule of GitHub before each heading
# whose anchors differ, so that the old links keep their place.

# The top of the main page: what tile57 is, two buttons, and a chart. It
# takes the place of the <h1> of docs/docs/intro.md.
set home {<div class="home-top"><h1 id="tile57">Nautical charts for any app</h1>
<p class="home-lead">tile57 turns the official charts of NOAA and other hydrographic offices into maps: on a web page, in your own program, or on paper.</p>
<p class="home-go"><a class="go" href="demo/">Try it in your browser</a> <a href="getting-started/">Get started</a></p>
<a href="demo/"><picture><source media="(max-width: 700px)" srcset="img/gen/home-phone.png"><img src="img/gen/home.png" width="1800" height="900" alt="A chart of Annapolis Harbor, drawn by tile57"></picture></a>
<p class="home-by">Annapolis Harbor, drawn by tile57 from a free chart of NOAA.</p></div>
}

proc html {page body} {
    global home
    if {[dict get $page page] eq "" && ![regsub {<h1[^>]*>.*?</h1>} $body [string map {& \\&} $home] body]} {
        error "docs/docs/intro.md has no title"
    }
    set out ""
    set at 0
    while {[regexp -start $at -indices {<h[1-6] id="([^"]*?)"[^>]*?>(.*?)(?:<a class="anchor"|</h[1-6]>)} $body all id text]} {
        set new [string range $body {*}$id]
        set t [regsub -all {<[^>]*>} [string range $body {*}$text] ""]
        set t [string map {&amp; & &lt; < &gt; > &quot; \" &#39; '} $t]
        set gh [string map {" " -} [regsub -all {[^[:alnum:] _-]} [string tolower [string trim $t]] ""]]
        append out [string range $body $at [expr {[lindex $all 0] - 1}]]
        if {$gh ne "" && $gh ne $new} { append out "<span id=\"$gh\"></span>" }
        append out [string range $body {*}$all]
        set at [expr {[lindex $all 1] + 1}]
    }
    append out [string range $body $at end]
    return $out
}
