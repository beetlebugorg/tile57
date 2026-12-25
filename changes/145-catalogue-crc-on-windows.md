<!-- area: Safety -->
- **On Windows, a bake checks each chart against the CRC of its catalogue** (#145). A chart in a folder below its catalogue was baked with no check and no word, so a chart damaged on its way could show a wrong depth. The number of the bake goes up to 6, so each app bakes its charts again.
