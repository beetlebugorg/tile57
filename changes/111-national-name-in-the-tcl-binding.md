<!-- area: Fixes -->
- **`$chart display` and `$chart portray` of the Tcl binding give the national name of an object.** With a language other than `eng`, they gave the English name, and the chart showed the national one (NOBJNM). The Zig API `tile57.portray` had the same fault. (#111)
