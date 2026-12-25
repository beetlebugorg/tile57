# Known limitations

> [!WARNING]
> tile57 is not a navigation product. Do not use it to navigate. NOAA ENC charts are U.S. public domain and are not for navigation. This renderer adds its own gaps.

tile57 runs the S-101 Portrayal Catalogue of the IHO. On the test charts (`US4MD81M.000`, and `US5MD1MC.000` with its updates), each feature portrays with no rule error. This includes depth areas and contours, soundings, coastline and land, buoys and beacons, lights with sector legs and arcs, dangers (obstructions, wrecks, and rocks), data quality zones, restricted areas, anchorage areas, and text labels.

## Faults that could hide a danger

A comparison with the reference plots of IHO S-64 on 2026-12-22 found two faults. Both are fixed on the main branch, and no release has the fixes yet.

- **Shallow water could show the color of deep water.** An area with a hole could lose the hole where a tile border cuts it. The fill of the deep area then covered the shallow area, and the wrong color ended in a straight line.
- **A danger could be missing.** A chart library and the chart handle of the API chose the isolated dangers one time, for a safety contour of 30 m. With another contour, dangers could be missing in the display categories Base and Standard.

**Bake your charts again.** A chart library of an older tile57 keeps the wrong fills, and it has the dangers for a safety contour of 30 m only. Each danger in it that is not known to be deeper than the safety contour of the mariner shows in the category Base, with the symbol for 30 m ([Dangers](tile-schema.md#dangers)).

In each output, ground with no depth area has the color for no data (`NODTA`). In the MapLibre style, that color is the background layer. This is fixed on the main branch, and no release has the fix yet. A style from release 0.4.0 or earlier has the color of deep water there: do not read that color as a depth, and make the style again with a build of main.

[The conformance results](https://beetlebug.org/tile57/conformance/) list the other faults that the tests found.

## Where tile57 differs from the rules on purpose

- **A danger over water of unknown depth keeps the isolated danger symbol.** Water of unknown depth is an unsurveyed area (`UNSARE`), or a depth area with no shoal depth (`DEPARE` with no `DRVAL1`). S-52 PresLib 13.2.19 and S-101 DCEG 30.4 count it as unsafe water. The danger then has only its own symbol, outside the category Base. tile57 counts the depth as not known, and the danger is an isolated danger (`ISODGR01`) in the category Base for each safety contour that is not shoaler than the danger. The reason: a known danger must not leave the standard display. One case follows S-52 and the plots of S-64 5.1: a danger with a known depth (`VALSOU`) that lies partly in an unsurveyed area. The water with a survey decides there. When that water is unsafe, the danger has its own symbol in the category Other, or the symbol of an isolated danger when the dangers in shallow water are on.
- **A danger of an S-101 chart with no depth and no water level counts as a danger.** The rules of the release 2.1.0 find no depth for a wreck with neither (`WRECKS05`). It then has no isolated danger symbol, and it is outside the category Base. S-101 DCEG 30.1 does not permit such a chart. tile57 gives the wreck the careful depth that it gives a wreck of an S-57 chart. An obstruction, a rock, or a wreck that shows above the water and has no depth also gets one, so it stays in the category Base.
- **The labels are readable by default.** The S-101 rules put `by` or `bn` before the name of a buoy or a beacon, and write the seabed as an abbreviation (`S`). tile57 shows the name alone and the seabed in words (`sand`). The setting `official_text` (`--official-text`) shows the text of the rules.

- **The safety contour is 10 m by default.** S-52 (3.2.2) says 30 m for a mariner who sets none. A program for ships asks its user, or sets 30 m.

## What your program must show

tile57 draws the chart. An ECDIS shows more than that, and tile57 has no part for it. A program for navigation does these itself:

- **The overscale number,** such as "X1.3", when the display is larger than the compilation scale of the chart (S-52 PresLib 10.1.10.1).
- **A word that a chart of larger scale is there,** when the view comes near to one (10.1.10.3).
- **A word that the thick line is not at the safety contour of the mariner.** When the chart has no contour of that depth, the next deeper one shows (S-52 3.2.2), and tile57 does not say so.
- **The alarms.** tile57 does not know where the ship is. It gives no alarm for the safety contour, a danger, or an area with rules.
- **The bar for the scale and the arrow to the north** (10.5.1, 10.5.4).
- **A message for a cancelled chart,** when the program draws from the tiles or with the surface or GPU calls. See [Updates](#updates).

## The scope of this page

A run with no rule error is not a full S-52 display. This page lists the parts that are not complete. The list comes from the code of the engine.

## Native S-101 charts

tile57 reads a native S-101 chart (S-100 Part 10a) into the S-101 portrayal model with no conversion. The engine finds the format from the file, so `png`, `bake`, and the C API read a native S-101 `.000` file. The engine applies the sequential update files (`.001` and after): it inserts, deletes, and modifies records by their identity.

On the SHOM test datasets of France and on the S-164 conformance set of updates, each feature portrays with no error. This includes complex attributes, such as light sectors and buoy topmarks. The pick report gives the S-101 class of each feature and its full attribute tree, with the nested complex attributes. Text stays UTF-8.

One part of native S-101 is not complete:

- **Associations between features.** The reader parses the `FASC` and `INAS` records. The query report does not resolve the StructureEquipment relation (for example, a light that its beacon supports), so it does not group related features. The test charts have no portrayal that uses this relation.

## Updates

A chart that its producer cancels keeps its last features. The report of the open and the line `CHART CANCELLED` say that it is withdrawn. The compositor leaves such a chart out, with each copy of it that is not newer. A view of the chart by itself has a band with "CANCELLED CHART" and stripes over the chart, and no setting hides them. The tiles have the stripes and not the band: a host that draws from tiles, or with the surface or GPU calls, reads `cancelled` in the report and shows its own message. An archive from an earlier version of tile57 can have no mark of the cancellation, so bake the chart again. An update states its edition, so an update of an older edition in the folder does not apply. A cancellation has the edition 0 in place of the edition that it ends, so its date decides: one that is older than the chart does not cancel it.

A file that is cut between two records opens with the records that it has. The report gives the count of the records that are missing.

## The conversion from S-57 to S-101

The portrayal rules are S-101 rules. An S-57 chart goes through a converter (`src/s101/adapter.zig`) before the rules run. A native S-101 chart does not. S-57 has no exact S-101 equivalent. The converter follows the conversion guidance of IHO S-65, and its result is best effort:

- **S-101 content with no S-57 source stays absent.** The converter adds no S-101 attribute or feature that S-57 does not have. A rule that tests such an attribute takes its fallback branch.
- **A national name has no language.** S-57 stores one `NOBJNM` for each feature. It records only the lexical level of the text (S-57 Part 3, clause 2.4), which is a set of characters and not a language. The converter writes it as a second `featureName` with the ISO 639-2 code `und` (undetermined). The language setting of the mariner then gets this name for any code. S-101 permits several `featureName` entries in different languages. An S-57 source gives at most one.
- **An object with no S-101 class falls back or goes out.** Seven S-57 object classes with no S-101 equivalent have the symbol that S-52 gives them: `ICNARE`, `T_HMON`, `T_NHMN`, `T_TIMS`, `TS_PNH`, `TS_PRH`, and `TS_TIS`. Each other one has the S-52 question mark (`QUESMRK1`), on its point, its line, or its edge. When the S-65 guidance says that S-101 does not keep the object, the converter drops it. An example is a recommended track with area geometry.

## Gaps of the portrayal

- **Some keys of the portrayal instructions have no effect.** The translator of the instructions (`src/s101/instructions.zig`) reads the keys that the catalogue uses: point, line, and text instructions, color fills, area fills, viewing groups, and the constructions `AugmentedRay`, `ArcByRadius`, and `AugmentedPoint`. The light sector legs and arcs use these constructions. The translator skips these keys:
  - `AugmentedPath`: the figures of a group draw one by one, not as one path.
  - `AlertReference`: alert metadata of an ECDIS, with no visual effect.
  - `Hover` and `TextVerticalOffset`.
  - `LinePlacement`: a symbol or a text on a line is always at the middle of the line, as almost each rule asks.
  - The standalone forms of `ScaleMinimum`, `ScaleMaximum`, and `Dash`. The translator reads only a `ScaleMinimum` with no limit, which the rules give to a danger in safe water.
- **A sector figure has its size at whole zooms only.** The rings, arcs, and short legs of a light are lines in the tiles, and a tile has them at the size for its own zoom. A map stretches the tile between two zooms, so a ring of 26 mm grows up to 52 mm just before the next zoom. The renderers of tile57 show a tile at 256 px, and a figure has half its size there at a whole zoom.
- **A sector figure can stop at the edge of a tile outside its chart.** The compositor keeps the sector legs and arcs of a light whole across the borders of ownership. They are decorations of fixed size at the light, and the face clip does not cut them. In a tile where the chart of the light owns no ground, the compositor does not read that chart. A figure near the edge of the ground of its chart (about one tile) can stop at the edge of that tile. A leg with a length on the ground can reach further.
- **Some branches of the rules never run.** tile57 runs the rules of the release 2.1.0 with no change, so these faults of the release show:
  - A cable area for telephone or telegraph cables has the symbol of each other cable area. The rule compares the list of the categories with one number.
  - The text of a directional light has no "Dir", and the text of a fog detector light has no "Fog Det Lt". The Feature Catalogue has no value for a directional light in the category of light, and the rule of the fog detector light gives a number where the text rule reads a list.
- **Some rules accept only one primitive.** An S-101 rule can handle one primitive only. For example, the rule of RecommendedTrack accepts a curve only. A chart that encodes such a feature with another primitive, such as an area, causes an error in the rule, and the feature does not draw.
- **The ring of a low-accuracy sounding ignores the spatial QUAPOS.** The rule SNDFRM04 draws the ring from the quality attributes of the sounding (QUASOU and STATUS) and from the quality of position of the geometry (QUAPOS). For a feature of the class SOUNDG, the engine does not read the QUAPOS. A sounding that has only the spatial QUAPOS gets no ring. The depth of a wreck, a rock, or an obstruction gets the ring. The dash of a line with an approximate position uses the spatial QUAPOS.
- **An M_NSYS with no ORIENT does not show.** S-101 draws only a local direction of buoyage, which is an M_NSYS area with ORIENT. The limit between the IALA-A and IALA-B systems (the line style MARSYS51 of S-52) shows only with `show_meta_bounds`.

## Gaps of the display and the style

- **The embedded font has Latin, Greek, and Cyrillic.** A label in another script draws with the bundled Noto Sans, which has no glyphs for it, so the label shows boxes. Set `TILE57_FONT_FALLBACK` to the path of a TrueType file or collection that has the script. The pixel outputs then draw each codepoint that the bundled face does not have from the fallback face. The PDF and vector outputs embed one face for each label, so a label with two scripts still draws the fallback glyphs from the bundled face. A host that gives its own face through the surface callbacks does not have this gap.
- **The overscale pattern can show with one scale on the display.** The pattern `OVERSC01` belongs to a display with charts of two scales ([Architecture](architecture.md)). A tile cannot know which other tiles are on the display, so it has the pattern when a finer chart is within 24 tiles. When that chart is just outside of the display, the pattern shows too.
- **A part of a chart with a coarser scale of its own (`M_CSCL`) has no overscale pattern.** S-52 clause 10.1.10 asks to take this scale into account. tile57 draws the limit of the part, but it uses the scale of the whole chart for the pattern. For S-101 charts it does not draw the limit either.
- **Some objects show at a smaller scale than their SCAMIN says.** The bake raises a SCAMIN to the scale where the band of the chart begins, 1:36,000 for a harbor chart ([Scales](concepts/scales.md#scamin)). S-52 PresLib 10.4.2 hides an object below its SCAMIN. No object is lost by it, and the chart is fuller.
- **Soundings with no SCAMIN go away when the view is far out.** A chart whose producer gave its soundings no SCAMIN shows them down to half its compilation scale. A chart of 1:12,000 has none at 1:30,000. S-52 PresLib 10.4.2 hides an object only by its SCAMIN. `ignore_scamin` does not bring them back ([#110](https://github.com/beetlebugorg/tile57/issues/110)).
- **Two lines on one edge both draw.** Where the edges of two objects are the same line of the chart, S-52 PresLib 10.3.4.1 draws only the line of the higher priority. In tile57 the weaker line can lie on the stronger one ([#113](https://github.com/beetlebugorg/tile57/issues/113)).
- **With `ignore_scamin`, only the dangers show at each scale.** The bake writes wrecks, rocks, and obstructions into the tiles of each zoom. Each other object, such as a buoy or a sounding, is in the tiles of the band of its chart, and below them to at most twice its SCAMIN. On the sample chart, `Lake Ogleton Buoy 7` has `SCAMIN = 29999` and ends at about 1:56,000. S-52 PresLib 10.4.2 asks for all objects.
- **SCAMIN gates go to whole zooms outside bucket mode.** With a SCAMIN manifest, the style makes one layer for each value, with the exact fractional zoom. The zoom filter with no manifest and the filter gate mode also use the value of each feature. MapLibre evaluates filters at whole zoom steps, so a feature shows or hides at a whole zoom, not at its exact 1:N scale.

The bake of the `tile57` program runs the same S-101 portrayal as the live chart path, so a baked archive matches the live output. The native PNG and PDF renderer has its own list of gaps: see [Rendering](rendering.md#gaps).

## The open of an ENC_ROOT

The open of an ENC_ROOT (`Chart.openPath` or `openChartsStreaming`) makes a small spatial index: the band and the bounding box of each chart. It reads the bytes of a chart only when a query of metadata or features needs them. The open takes seconds, and the memory stays within a bound. This open gives metadata and features only. Tiles and views come from a bake: bake each chart one time, then compose.

- **The bake is the import step.** A bake of the full NOAA catalogue takes minutes, one time (`tile57 bake` or `tile57_bake_tree`). A bake of a region takes less time. A second run of `tile57_bake_tree` is incremental: only the charts with a changed source bake again. A second run of `tile57 bake` bakes each chart again.
- **The scan of the index takes time.** A streaming open of the full catalogue reads the header of each chart one time. This takes a few seconds.
- **The style sets the lowest zoom.** The `minzoom` of the vector source of the generated style is the lowest zoom of the bake (default 8). MapLibre asks for no tile below the `minzoom` of a source, so nothing draws below it.
