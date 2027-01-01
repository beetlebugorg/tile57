<!-- area: Fixes -->
- **An error of `tile57 bake` names the input that did not open.** `tile57 bake NOFOLDER -o out` printed `error: cannot open ENC_ROOT`, ended with the status 2 of a wrong command line, and left an empty folder `out`. Now it prints `error: NOFOLDER: file not found`, ends with 1, and makes the output folder only when the input has a chart.
