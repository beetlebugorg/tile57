<!-- area: Charts -->
- **A picture for a page has words of their true size on a phone.** A page without WebGPU asked for a picture of the device pixels and showed it at half size on a screen of density 2, so each word and symbol was half as large. `chartPng`, `composePng`, and the worker's `png` accept `pixelRatio` now, which the engine reads as the density of the screen, and the demo passes it.
