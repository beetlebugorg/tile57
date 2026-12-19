# Audit of the docs

This audit compares each page of the docs with the docs standard of the org. The standard has these parts:

- The prose rules: short sentences, one idea in each, active voice, present tense, one word for each meaning, no figures of speech, commands for instructions, and lists for sequences. Each sentence states a fact that the code shows.
- The forms of command text: placeholders in capitals (FILE, DIR), optional parts in `?...?`, a `sh` block for a command, a `console` block for a command and its output, and alerts `> [!NOTE]` and `> [!WARNING]` only.
- A reference: one entry for each CLI command and for each function of the C API, with a synopsis, the options, the errors, and examples that a tool runs. A check fails when a command or a function has no entry.
- The site: Flight Manual, with the style of beetlebug and the search, and no other site generator.

The counts below come from a scan of the pages on the branch `docs-quality`. "Dashes" is the count of em dashes, and "bold" is the count of `**` pairs.

## The faults of all pages

- Each page in `docs/docs/` except `rendering.md` and `gpu-rendering.md` starts with the front matter of Docusaurus. The plugin `docs/fm/docusaurus.tcl` removes it at build time.
- The notes use the admonitions of Docusaurus (`:::info`, `:::tip`, `:::warning`). The plugin changes them to alerts.
- The links use the forms of Docusaurus: a root path such as `/demo`, and a bare page id such as `raster-charts`. The plugin changes them.
- The prose has many em dashes (330 on the pages, 135 in `include/tile57.h`), semicolons that join clauses, bold text for emphasis, and long sentences with several ideas.
- The pages use placeholders in angle brackets (`<cell.000>`, `<out-dir>`) and optional parts in square brackets (`[--rules DIR]`).
- No page has an example that a tool runs. Some examples are wrong (see the pages below).
- There is no reference. The CLI page describes 21 of the 29 commands, and names 4 more as diagnostics. The C API pages describe most functions in prose, but no list of functions is complete, and no check finds a function with no entry.

## The pages

| Page | Lines | Dashes | Gaps |
|---|---|---|---|
| `README.md` | 99 | 0 | Emoji in the headings and links. Marketing phrases ("ready to draw", "tomorrow's charts", "out of the box"). The build line says Zig 0.16 only. |
| `intro.md` | 108 | 21 | 66 bold marks. The pipeline diagram shows only the S-57 path. Long sentences. |
| `installation.md` | 116 | 8 | Version 0.3.0 in the commands, not a variable. The target list and the "Runtime knob" section mix facts in one paragraph. |
| `getting-started.md` | 161 | 10 | The C example uses `tile57_compose_open` with a partition path but no check of its status. The commands use `$T`, not the name of the program. |
| `cli.md` | 212 | 16 | No synopsis form. No `--no-aux`, `--save-partition`, `--scan`, `--css`, or the mariner flags of `png`. `raster`, `emit-glyphs`, `fcattrs`, and `gpudbg` have no section. The usage of the bake names `<out>/<STEM>/<STEM>.pmtiles`, and the page names `<out>/tiles/<STEM>.pmtiles`. |
| `c-api.md` | 50 | 9 | An overview with no list of functions. |
| `api/errors-lifecycle.md` | 84 | 6 | Good facts. Admonitions, dashes. |
| `api/bake.md` | 88 | 9 | No entry for `tile57_bake_zip`, `tile57_zip_list`, `tile57_zip_extract`, `tile57_bake_zip_charts`, `tile57_bake_zip_rasters`, `tile57_bake_partition_debug`. |
| `api/render.md` | 443 | 42 | The longest page. Many semicolons and dashes. Several sections repeat the text of `rendering.md`. |
| `api/compose.md` | 114 | 10 | No entry for `tile57_compose_tree`, `tile57_compose_max_zoom_at`, `tile57_compose_skipped`, `tile57_aux_*`. |
| `api/assets.md` | 41 | 3 | No entry for the glyph and font calls. |
| `api/style.md` | 125 | 3 | Good structure. Semicolons. |
| `zig-api.md` and `zig/*.md` | 675 | 55 | The same faults as the C pages. The Zig API has no check: the reference covers the C API and the CLI only. |
| `architecture.md` | 205 | 22 | A table row of `engine` and `tile57` is outside the table. The text names an old design ("the old `smax`-tagged carry-down"). |
| `rendering.md` | 239 | 34 | No front matter, so its title comes from the H1. Figures of speech ("the one-paragraph version", "papers over it"). |
| `gpu-rendering.md` | 244 | 17 | History of the design ("started life in a host"). 35 semicolons. |
| `tile-schema.md` | 161 | 5 | Good tables. Names an earlier schema version. |
| `raster-charts.md` | 223 | 1 | Close to the standard. The bake text names `<out>/<STEM>/<STEM>.pmtiles`, and the CLI page names `<out>/tiles/<STEM>.pmtiles`: the code decides. |
| `wasm.md` | 144 | 8 | A root link `/demo`. |
| `limitations.md` | 146 | 13 | Bold labels in sentences, "an honest list". |
| `contributing.md` | 111 | 26 | Repeats the text of the README. 40 bold marks. |
| `include/tile57.h` | 1,907 | 135 | The comments of the header are the source of the C reference. Not a page of the site: no change in this branch. |

## The site

The site already builds with Flight Manual (`site.fm`). The plugin `docs/fm/docusaurus.tcl` reads the forms of Docusaurus in the pages, and `docs/fm/tile57.tcl` adds the page of the live demo. No config, sidebar, or package file of Docusaurus is left in `docs/`. The search is on by default. The workflow uses the action of Flight Manual at v1.0.0-alpha.3.

## The plan

1. Rewrite each user page to the rules, and change the forms of Docusaurus to the forms of Flight Manual. Remove the parts of `docusaurus.tcl` that the pages no longer need, and keep the anchors of the old URLs.
2. Add the reference in `docs/reference/`: one entry for each CLI command and each function of the C API. Add `tools/ref-coverage.tcl`, which fails when a command or a function has no entry, and runs the examples of the CLI entries.
3. Move the action of Flight Manual to v1.0.0-alpha.10, and add the reference pages to `site.fm`.
