<!-- area: API -->
- **A map with tiles of 512 pixels has its symbols along a line at the right distance, from Go and JavaScript too.** `SetPxPerTile` in Go and `composeSetPxPerTile` in JavaScript tell the compositor how wide the map draws a tile. MapLibre draws 512, and without the call the crossed anchors around a no-anchoring area stood two times too far apart. Go also has `Warmup`.
