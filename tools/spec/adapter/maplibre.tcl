# The MapLibre adapter: the contract (ADAPTER.md of the suite) over MapLibre
# output (a style.json and its tile sources), read with the query of charttable in
# the runner (adapter::_ml). It answers the level portrayal, and fills the
# item fields kind, id, color, and order: the rest of a display item is not
# in MapLibre output. The build program writes the output: by default the
# tile57 CLI, through tools/spec/build/tile57-maplibre.tcl.

namespace eval adapter {}

proc adapter::contract {} { return 1 }
proc adapter::levels {} { adapter::_ml levels }
proc adapter::fields {} { adapter::_ml fields }
proc adapter::reset {} { adapter::_ml reset }
proc adapter::build {path} { adapter::_ml build $path }
proc adapter::mariner {settings} { adapter::_ml mariner $settings }
proc adapter::display {lon lat scale} { adapter::_ml display $lon $lat $scale }
