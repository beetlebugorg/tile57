<!-- area: Speed -->
- **The first picture of a chart on the graphics card draws no symbol twice.** To know the place of each symbol in the sheet, the engine drew every symbol of the catalogue and threw the pixels away. Now it takes only the sizes. `tile57.sprite.spriteMlnOpts` with `want_pixels = false` returns an empty JSON now, and not only an empty PNG.
