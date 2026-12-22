# The adapter in another process: each verb of the contract (ADAPTER.md of
# the suite) goes to the adapter program as one JSON line, through the
# native command adapter::_exec of the runner. The runner made the handshake
# (`contract`, `levels`, and `fields`) at the start. `build` and `mariner`
# only record the case: the runner runs the build program of --build, and
# sends the build request, at the first question after them.

namespace eval adapter {}

proc adapter::contract {} { adapter::_exec contract }
proc adapter::levels {} { adapter::_exec levels }
proc adapter::fields {} { adapter::_exec fields }
proc adapter::reset {} { adapter::_exec reset }
proc adapter::build {path} { adapter::_exec build $path }
proc adapter::mariner {settings} { adapter::_exec mariner $settings }
proc adapter::display {lon lat scale} { adapter::_exec display $lon $lat $scale }
proc adapter::data {lon lat scale} { adapter::_exec data $lon $lat $scale }
proc adapter::features {} { adapter::_exec features }
proc adapter::portray {id} { adapter::_exec portray $id }
