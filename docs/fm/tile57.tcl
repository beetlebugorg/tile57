# The plugin of the tile57 docs site for Flight Manual (site.fm). The hook
# pages adds the page demo/: the wasm chartplotter of demo-app/ in a
# frame. The docs workflow builds the engine as wasm and puts the app in
# docs/static/demo-app/. Same origin, so drag and drop, the worker, and
# WebGPU work inside the frame, and allowfullscreen lets its full screen
# button work.

proc pages {list} {
    set body {<h1>Live demo</h1>
<p>A chartplotter in your browser: tile57, compiled to WebAssembly, bakes S-57 charts and renders S-52 views, with no server. Open it <a href="../demo-app/">in its own tab</a>.</p>
<iframe src="../demo-app/" title="tile57 wasm chartplotter" allowfullscreen style="display:block;width:100%;height:calc(100vh - 140px);min-height:480px;border:1px solid var(--line)"></iframe>
}
    lappend list [dict create src "" page demo/ group "" label "Live demo" menu 0 body $body \
        description "A chartplotter running in your browser: tile57 compiled to WebAssembly bakes S-57 charts and renders S-52 views, with no server."]
    return $list
}
