# The engine of the app: the only file that calls tile57::. A change of a
# command of the tile57:: package changes this file only.

namespace eval engine {}

# The version of tile57.
proc engine::version {} {
    return [tile57::version]
}

# The items of one kind: symbol, linestyle, pattern, or color. Each item
# is a dict with the keys id and description.
proc engine::list {kind} {
    return [tile57::symbology list $kind]
}

# The PNG bytes of one item. PARAMS is a dict of the drawing parameters.
proc engine::png {kind id {params {}}} {
    return [tile57::symbology png $kind $id $params]
}
