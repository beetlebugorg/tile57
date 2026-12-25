# The drawing file

`tile57 drawing` writes a view of a chart as one file. The file has everything that a program needs to draw the view: the shapes, the signs, the texts, their order, and their colors. The program needs no chart engine and no portrayal rules.

Use it where tile57 cannot run, such as a small board with no operating system. With tile57 in your program, use the [C API](c-api.md): it also has the report of an object and the settings of the mariner. A drawing file has the settings of the moment when it was written.

**A drawing file is not for navigation.** It does not follow an update of the chart, and nothing in it says that it is old.

## Write one

```sh
tile57 bake US5MD1MC.000 -o out
tile57 drawing out --view -76.4767,38.9763,14 --size 1600x960 -o annapolis.t57
```

The size is the ground that the file covers. A view larger than the screen gives room to move. The harbor of Annapolis at zoom 14, 1600 by 960 pixels, is 6,100 items with 30,000 points in 761 KB. 207 KB of it are the triangles.

`--area` writes a region in place of a view: a file of blocks for each zoom, so that a program moves over a whole bay with only a few blocks in memory.

```sh
tile57 drawing out --area -76.60,38.85,-76.35,39.05 --zooms 11-16 -o bay.t57
```

## Show one

`tools/drawing/view.tcl` shows a file in a window of [ztk](https://beetlebug.org/ztk/), a view or a region. A drag moves the chart, the wheel zooms, and the key n goes through the palettes. `tools/drawing/drawing.tcl` reads the file and makes the items of a canvas, in 300 lines. `tools/drawing/region.tcl` moves over a region: it loads the blocks near the screen, and forgets those that are far away.

## The form

Each number is little endian. `u8`, `u16`, and `u32` are whole numbers with no sign, and `f32` and `f64` are floating point numbers.

A place is two `f32`, x and y, in pixels of the view. The center of the view is 0, 0, and y goes down. A screen with two pixels for each point draws them twice as far apart.

The head has 48 bytes:

| Offset | Type | Value |
|---|---|---|
| 0 | 8 bytes | `T57DRAW1` |
| 8 | 3 `f64` | The longitude, the latitude, and the zoom of the center |
| 32 | 2 `u32` | The width and the height of the view |
| 40 | `f32` | The ratio of the pictures: 2 for a screen with two pixels for each point |
| 44 | `u32` | The number of parts |

Then comes one row of 16 bytes for each part: its name (4 bytes), a count, the offset in the file, and the length in bytes. Each offset is a multiple of 4. A reader skips a part with a name that it does not know.

| Part | Count | Content |
|---|---|---|
| `PALE` | Colors | For each color three times R, G, B, A: day, dusk, and night. Color 0 is the ground where there is no chart. |
| `TEXT` | Texts | UTF-8, each text on a line. |
| `SIGN` | Pictures | For each picture of a sign four `u16`: x, y, width, and height in the sheet. A sign that the catalogue does not have is one clear pixel. |
| `SIG0`, `SIG1`, `SIG2` | 1 | The sheet as PNG, for day, dusk, and night. |
| `PATT`, `PAT0`, `PAT1`, `PAT2` | | The same for the pictures of the patterns. |
| `RUNS` | Runs | The order of the paint, 32 bytes for each run. |
| `DATA` | Items | The items of the runs. |
| `TRIA` | Triangles | The areas and the patterns as triangles, for a graphics chip. |

A run is a number of items that share a look, and at most 100 signs. Draw the runs in the order of the file, and the items of a run in their order.

| Offset | Type | Value |
|---|---|---|
| 0 | `u8` | The kind: 0 area, 1 line, 2 pattern, 3 sign, 4 text |
| 1 | `u8` | An area or a line: 1 for the even-odd rule, 0 for the nonzero rule, and 2 more for a figure. A text: 0 regular, 1 bold, 2 italic |
| 2 | `u16` | 0 |
| 4 | `u32` | The color. A pattern: its picture |
| 8 | `u32` | A text: the color of its halo. Alpha 0 is no halo. An area or a pattern: the offset of its triangles in `TRIA` |
| 12 | `f32` | The width of a line, or the size of a text, in pixels |
| 16 | 2 `f32` | The dash and the gap of a line. 0 is a solid line. A text: the width of its halo in pixels, and 0 |
| 24 | `u32` | The number of items, N |
| 28 | `u32` | The offset of the items in `DATA` |

The items are lists, one after the other. An area, a line, and a pattern have:

1. N `u32`: the scale limit of each item. The item shows when the scale 1:S of the screen has an S of at most this number. 0 is always.
2. N `u32`: the number of rings or lines of each item.
3. One `u32` for each of these rings: the number of its points. A ring of an area does not repeat its first point.
4. A figure only, N places.
5. The points. Those of a figure are from its place.

A figure is the arc or the sector of a light. It keeps its size when the chart zooms: only its place moves. A pattern has the even-odd rule.

A sign and a text have:

1. N `u32`: the scale limit.
2. N `u32`: the picture of the sign, or the number of the text.
3. N `u32`: 1 when the item turns with the chart, 0 when it stays upright on the screen.
4. N `f32`: the angle in degrees, clockwise.
5. A text only, N times two `f32`: the way from the place to the left end of the baseline, before the turn.
6. N places. The middle of the picture of a sign is at its place.

The triangles of a run of areas or patterns have:

1. N `u32`: the number of triangles of each item.
2. One `u32`: the number of places of the run, at most 65,535.
3. These places.
4. Three `u16` for each triangle: its places, counted from the first place of the run.

The triangles and the points give the same shape. A program needs only one of the two.

The sizes of signs, texts, and figures, and the widths of lines, are sizes on the screen. They stay the same when the chart zooms.

## The room of a text

No text of the file covers another one. A text that has no room at a zoom has a scale limit from which it has room, and a text with no room at any zoom of its block is not in the file. So a reader needs only the scale limits. When two texts meet, the first of this list stays:

1. The clearance of a bridge or a cable, the bearing of a leading line, the name and the channel of a pilot station, and the depth of a dredged area.
2. The description of a light.
3. The number of a contour.
4. The name of a light, a buoy, a beacon, or a wreck.
5. The name of a water area, and the kind of the seabed.
6. A name on land.

Each sign stays, and a sounding is a sign. No text covers the sign of a danger. A text of 3 to 6 covers no sounding, no light, no buoy, and no beacon.

A text with a sign at its place first tries the right, the left, the top, and the bottom of that sign. The depth of a dredged area tries other places in its area. When none is free, a text of 1 or 2 stays over the sounding. It has a thin edge in the color of the water there, so that both show.

S-52 draws each number of a contour. This file leaves one out when it has no room.

The halo of each other text is white by day and black at dusk and at night.

## A region

The file of a region starts with `T57AREA1`. The head, the table of the parts, and `PALE`, `SIGN`, `PATT`, and their pictures are the same. The place in the head is the middle of the region, and the zoom is the largest one. In place of the items it has two parts:

| Part | Count | Content |
|---|---|---|
| `LIST` | Blocks | For each block five `u32`: the zoom, the column, the row, and its offset and length in `BLOK`. The rows are in this order, so a program can search by halves. |
| `BLOK` | Blocks | The blocks, one after the other. |

A block is a drawing file for a square of 512 by 512 pixels. It has its own head, and the parts `TEXT`, `RUNS`, `DATA`, and `TRIA`. Its colors, signs, and patterns are those of the region. A program reads the head, the shared parts, and the list one time, and each block when it comes near.

At the zoom Z the world has 2 to the power of Z - 1 columns and rows. Column 0 starts at the longitude 180 W, and row 0 at the latitude 85.05 N of the web map. A square with no chart has no block.

Draw blocks side by side in three layers:

1. **The ground** of each block: its areas, lines, and patterns, but no figures. A shape goes a few pixels over the edge of its block, so cut the ground at the square, on whole pixels.
2. **The signs and the figures** of each block. Do not cut them: an item is in one block only, and it can reach into the next one.
3. **The texts** of each block, with no cut.

Between two zooms, show the blocks of the nearer one, larger or smaller by up to 1.4.

## Limits

- A file has the detail of its zoom. At a zoom two steps deeper, the lines show their corners, and the scale limits bring more signs.
- The room of a text is right from half a zoom below the zoom of the file to half a zoom above it, and to one zoom above the largest zoom of a region. Further away, texts can meet.
- `drawing.tcl` does not turn the chart.
