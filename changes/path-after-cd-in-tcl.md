<!-- area: Fixes -->
- **A path in a `tile57::` command counts from the folder of `cd`.** After a `cd`, a Tcl script that uses the files of the computer got "cannot open", because the command looked in the folder where the program started. The error now also gives the reason, such as "file not found".
