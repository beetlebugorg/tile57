# Live views and the archive control

A live chart opens a base file with its neighbouring updates. A missing
update, an unreadable update, a search that never ran or a cancellation
stops the open. Reopen when the files change. Keep the archive path for
distribution, offline tiles and comparison.

## Record cache

Open a source with `Chart.openCachedSource` and an empty byte slice on
the first visit. Draw the first view before asking for
`sourceCacheBytes`. Keep that result in private storage. On the next
visit pass it to the same open call along with the original path.

The cache holds resolved S-57 records, topology, point detail and
projection data. The name, contents and order of the files must still
match. A stale or damaged entry causes a new parse. Its checksum detects
accidental changes. Use only bytes made by the same trusted installation.
S-101 opens without this cache. Neither the cache nor a picture decides
whether a vessel can pass through an area.

A chart owns its active portrayal. Use `prepareView` to change settings
and `sourceView` to inspect its instructions before the next change.
Do not use one chart concurrently. A source view uses the same
instructions for drawing and picking. The view index shortlists features
in their original order. The arc or leg of a light can reach a view
from an anchor outside it.

## Repaint a rectangle

`Chart.retainView`, `retainSources` and `compose.retainView` produce an
independent drawing. It owns the resolved edges and patterns. It keeps
the label placement for the whole screen. The source quilt uses actual
coverage, compilation scales and a deterministic order at equal scale.
Give it one active edition of each named cell.

A patch repairs a fixed picture, such as the part of a chart exposed
when an overlay moves. Rebuild the frame whenever the camera, chart
revision, settings, palette or screen size changes. Keep the old frame
only until the new picture is ready. Release each patch and frame.

The C calls are in `include/tile57.h`. In JavaScript with an engine built
from this branch, supply the charts and view in one call.

```js
const frame = engine.frameOpen({
  charts, lon, lat, zoom, width, height, mariner
});
try {
  const { rgba, draws } = engine.frameRgba(frame, x, y, w, h);
  const pixels = new Uint8ClampedArray(rgba.buffer, rgba.byteOffset, rgba.length);
  context.putImageData(new ImageData(pixels, w, h), x, y);
} finally {
  engine.frameClose(frame);
}
```

## Reproduce the checks

Use Zig 0.17 and the normal project prerequisites for the live and
archive checks. The isolated rule tests need no catalogue.

```sh
zig build -Drule-check=true -Doptimize=debug test
zig test src/tiles/spatial.zig
zig test --dep tiles -Mroot=src/render/damage.zig -Mtiles=src/tiles/tiles.zig
node bindings/js/test/closed-handle.mjs
zig build test-live
zig build test-live -Drule-engine=mixed
zig build test-live -Drule-engine=zig
zig build prepare-cell verify-view -Doptimize=fast
```

The default engine is Lua. Mixed mode uses native rules where supported
and falls back to Lua. Strict Zig mode reports an unsupported rule. Use
it to find gaps before enabling a new native class. The fixture checks
cover changes of depth, picks, an absent depth, incomplete updates, cache
damage, detached frames and ownership at a seam. These checks are
regression tests. They do not establish compliance.

For a Washington base at update 5 in the working directory, try the
following commands with its updates alongside it.

```sh
zig-out/bin/tile57-prepare-cell US3WA1EF.000 5 - 7 --geometry -123 48.54166665 11.4253212 1280 840
zig-out/bin/tile57-prepare-cell US3WA1EF.000 5 cell.t57c 1 --geometry
zig-out/bin/tile57-verify-view source png US3WA1EF.000 5 -123 48.54166665 11.4253212 1280 840 10 10 source.png
zig-out/bin/tile57-verify-view archive png US3WA1EF.000 5 -123 48.54166665 11.4253212 1280 840 10 10 archive.png
```

Preparation ends at the in-memory bytes. A new output path also times
writing and rereading. The tool checks the restored records and ranks
against the parse. With `--geometry` it compares every assembled path,
coverage ring, safety run and masked boundary with the eager builder.
The optional view gives separate first and repeat geometry timings.
Those timings exclude rules and rasterization.

Use the view tool for end-to-end PNG or canvas timings. The canvas
target needs a dash for the output and counts emitted calls. Report the
input edition, final update, settings, build, machine and trial spread.
Keep the initial view, a repeated view, a settings change and repaint of
a fixed picture separate. Compare the actual pixels and the picks before
drawing conclusions about equivalence.
