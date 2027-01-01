<!-- area: Charts -->
- **tile57 says when an update of a chart is missing** (#104, #105, #117). A chart with a missing or damaged update opened like a complete one, and nothing said that it was old. Now each way to open a chart reports which updates are not in it, and why. The programs print a line `UPDATE NOT USED`, and `CHART CANCELLED` for a chart that its producer withdrew.
- **Native S-101 charts open with their updates** (#104, #105, #117), also in Tcl. An update with other scale factors than its base was refused before.
- **A chart with no features is an error** (#105), and a program exits with 1. It gave an empty chart before.
- **The live demo names what a chart lacks**, at the import and each time that you open your library again (#104). An error at the end of an import is gone too.
- **A search for a class of objects no longer reads as "there is none" when an update is missing** (#117). `tile57_enc_features` gives an empty list with the report then, and Go has `FeaturesReport`.
