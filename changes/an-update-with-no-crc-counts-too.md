<!-- area: Fixes -->
- **The line `CRC NOT CHECKED` of a bake counts a chart with an unchecked update too.** Before, it looked at the base chart alone.
- **A bake does not take `CATALOG.031` for an update.** A folder with updates and no chart gave the line `UPDATE NOT USED CATALOG.031`.
