<!-- area: Fixes -->
- **`$chart settings` of the Tcl binding keeps the memory of a chart small.** A change of a setting frees the drawing instructions of the settings before. They stayed until the chart closed, so a program that set the safety contour again and again grew with each call. The same values again keep the instructions, and the next `$chart at` does not make them anew.
