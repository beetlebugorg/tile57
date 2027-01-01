<!-- area: Safety -->
- **On Windows, a bake finds a damaged chart in a folder below its catalogue** (#145). It compared the CRC of a chart only when the chart was beside its `CATALOG.031`. So a chart that was damaged on its way could show a wrong depth, with no word about it. A chart that an older version baked is now outdated, so an app bakes it again.
- **A bake counts the charts that it cannot check** (#145). The line `CRC NOT CHECKED` appears when a catalogue gives the CRC of other files, but not the one of a chart.
