<!-- area: Safety -->
- **A traffic zone no longer hides the colors of the depth on a web map and in a PDF** (#118). The rules give a see-through color its transparency: 0.75 lets 75 % of the color below through. The MapLibre style read the number as the opposite, and a PDF drew each such color opaque. Now all outputs draw the same color. Make your styles again to get it.
