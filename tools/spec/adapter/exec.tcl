# The adapter in another process: each verb of spec/ADAPTER.md goes to the
# adapter program as one JSON line, through the native command
# adapter::_exec of the runner. The runner made the handshake (`levels`) at
# the start, and runs the build program of --build before each build.

namespace eval adapter {}

proc adapter::levels {} { adapter::_exec levels }
proc adapter::reset {} { adapter::_exec reset }
proc adapter::build {path} { adapter::_exec build $path }
proc adapter::mariner {settings} { adapter::_exec mariner $settings }
proc adapter::display {lon lat scale} { adapter::_exec display $lon $lat $scale }
proc adapter::data {lon lat scale} { adapter::_exec data $lon $lat $scale }
proc adapter::features {} { adapter::_exec features }
proc adapter::portray {id} { adapter::_exec portray $id }
