<!-- area: Fixes -->
- **A pick could stop the program.** `tile57_chart_query` and `tile57_compose_query` ended with "index out of bounds" at a zoom more than one level below the first level of the archives. An archive that starts at level 0 did not have the fault, so the charts of NOAA were safe.
