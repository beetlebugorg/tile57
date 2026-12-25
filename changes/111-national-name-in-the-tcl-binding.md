<!-- area: Fixes -->
- **`$chart display` and `$chart portray` of the Tcl binding give the national name of an object.** With a language other than `eng`, they gave the English name, and the chart showed the national one (NOBJNM). The Zig API `tile57.portray` had the same fault. `-mariner {preferred_language fra}` works too, where it gave the error "cannot be set". (#111)
