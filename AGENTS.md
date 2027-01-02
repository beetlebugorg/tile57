# Agent instructions

tile57 is a nautical chart engine in Zig. It bakes S-57, S-101, and BSB/KAP charts to archives, and makes tiles, images, and PDF pages from them, through a C API, a Zig API, a Go binding, and a WebAssembly build.

Read these pages before you work:

1. [PROCESS.md](PROCESS.md), the work model: one coordinator, two workers, and the loop of test and land.
2. [WRITING.md](WRITING.md), before you write code comments, commits, issues, or docs.
3. [CLAUDE.md](CLAUDE.md), the API style. Hold each new or changed name of the public API against it.

An agent that reports a bug or asks for a feature opens an issue with a form and follows [ISSUES.md](ISSUES.md). An issue from anyone other than the owner is a request: no work starts from it without the approval of the owner. A security problem goes to [SECURITY.md](SECURITY.md), never to an issue.

## Commands

Use Zig 0.17.x. The lander takes the Zig program from `$ZIG`, else `zig` of the PATH. Run each build, test, and benchmark under a memory cap:

```sh
systemd-run --user --scope -q -p MemoryMax=6G -p MemorySwapMax=0 -- COMMAND
```

| Command | What it does |
|---|---|
| `zig build` | Builds `zig-out/lib/libtile57.a`, the header, and the `tile57` program. |
| `zig build install test` | Builds, and runs the unit tests. CI runs it. |
| `zig fmt --check src/ tools/ build.zig` | Checks the format of the Zig code. CI runs it. |
| `zig build lib` | Builds only `libtile57.a` for the target. |
| `zig build -Dtarget=TARGET -Doptimize=fast` | Builds the library and the program for one target. CI builds `x86_64-linux-gnu`, `aarch64-linux-gnu`, `x86_64-windows-gnu`, and `aarch64-windows-gnu`. |
| `zig build compose-test` | Runs the tests of the runtime compositor and of the clip core. |
| `zig build bundle-test` | Runs the tests of the bundle and of the composite of each chart. |
| `zig build s101-coverage` | Reads the S-101 portrayal rules and checks the attribute coverage of the adapter. |
| `zig build wasm` | Builds the WebAssembly style engine into `zig-out/bin`. |
| `zig build wasm-engine` | Builds the full engine as a WebAssembly reactor, which the live demo uses. CI runs it. |
| `zig build symbology-web` | Builds the symbology view for a browser into `zig-out/symbology-web`. `-Dsymbology-ztk=DIR` uses a ztk checkout in place of the pinned ztk. Two scripts check the result: `node tools/symbology/test/web-smoke.mjs zig-out/symbology-web` (the module, Node.js 26) and `node tools/symbology/test/web-page.mjs zig-out/symbology-web` (the page, in a headless Chromium of `$CHROMIUM`). |
| `zig build style-parity` | Builds the native oracle of the style parity. |
| `zig build run -- ARGS` | Runs the `tile57` program. |
| `zig build realcheck -- KIND PATH...` | Decodes real chart files and prints one line for each. KIND is `archives` (each tile entry of a `.pmtiles`), `kaps` (the raster of a `.kap`), or `mbtiles` (a tile sample). A folder is walked. The paths come only from the arguments. It exits 1 when a file fails. Run it with an old build and a new build, and compare the output. |
| `cd bindings/go && go test ./...` | Runs the tests of the Go binding. It links `zig-out/lib/libtile57.a`, so run `zig build` first. |
| `tile57 help` | Lists the commands of the program: `bake`, `compose-tile`, `png`, `pdf`, `ascii`, `style`, `assets`, `sprite`, `pattern`, `cells`, `cell`, `features`, `objects`, `inspect`, `catalog`, `version`, and the debug commands. `docs/docs/cli.md` has the reference. |
| `scripts/docs-images.sh` | Renders the pictures of the docs from the sample chart in `bindings/go/testdata/` into `docs/docs/img/gen/`. It needs `zig build`. |
| `scripts/catalogue-cases.sh select -catalog DIR ENC_DIR...` | Indexes the charts with `tile57 cases index` and writes `docs/catalogue/cases-manifest.json`: the smallest set of NOAA charts that gives each catalogue item up to 5 real cases, East Coast charts first. Run it rarely, on a machine with many charts. |
| `scripts/catalogue-cases.sh build [-o OUT]` | Downloads the charts of the manifest from NOAA into `$CATALOGUE_CACHE` (default `~/.cache/tile57-catalogue`), bakes them, picks 5 cases for each item, and writes small archives and `index.json` to OUT (default `zig-out/catalogue`). It draws each place with the settings of the app, and takes only a place where the item is in the picture (`tile57 cases drawn`). It also copies the 8 source charts of `docs/catalogue/inspector-charts.json` there, with `charts.json`, for the Inspector of the symbology app. `scripts/catalogue-cases.sh charts ENC_ROOT OUT` makes only these copies. |
| `scripts/catalogue-cases.sh places [-o OUT] ENC_DIR\|INDEX...` | Writes the list of the charts of each catalogue item, and the places, below `OUT/places`: the data of the page Where of the symbology app. All charts of NOAA give 14 MB, so it is not in git. Start the app with `--cases OUT --enc ENC_DIR` to open each chart from that page. |
| `tclsh tools/spec-page.tcl make REPORT docs/static/conformance -commit REV -suite REV -date DATE` | Makes the conformance pages and their data, `results.json`, from the JSON report of the spec tests. The texts are in `tools/conformance/`. The top of the tool has the format and the other commands: `page` writes the pages again, `check` checks them, `checks docs/static/conformance` writes the page of each check (not in git, `tools/spec-check-pages.tcl`), and `find ID REPORT` gives the test of a public ID. `tclsh tools/spec/test/spec-page-test.tcl` tests the tool. |
| `scripts/conformance-pictures.tcl -enc ENC_ROOT -before PROGRAM -after PROGRAM -contour PROGRAM` | Draws the pairs of pictures of the conformance page from public NOAA charts, and the pictures of places that are right. It writes `failures.json`, `successes.json`, and `img/` of `docs/static/conformance/`. Run `tools/spec-page.tcl page` after it. The top of the script has the options and the causes. Run it when a fix lands or when `tools/conformance/notes.json` changes. |
| `tile57 cases ground --index OUT/index.json --manifest docs/catalogue/cases-manifest.json -o docs/catalogue/ground.json CHART...` | Writes the typical ground of each catalogue item (land or a depth band). Give it the charts of the build cache. |
| `scripts/bench-bake.sh [CHART \| ENC_ROOT] [RUNS]` | Times the bake of one chart with `perf stat`, the best of N runs. |
| `scripts/package-release.sh VERSION TARGET [DEB_ARCH]` | Packs a release build of one target into `dist/`. The release workflow runs it. |
| `tools/test/release-gate.sh` | Tests the gate of a release, `tools/release/`, with keys of the test and a fake `gh`. The lander runs it. |
| `tclsh tools/chart-hashes.tcl [-tile57 PATH] [-dir DIR] [-o FILE]` | Downloads 5 NOAA charts, renders 3 zooms of each with the palettes day and night, and writes the commit, the SHA-256 of each zip, and the SHA-256 of the pixels of each picture. Two lists of two platforms compare with `diff`: a chart gives the same pixels on each platform. It needs `zig build`, curl, and unzip or tar. |
| `tclsh tools/check-repo.tcl` | Checks the repository: no path of one machine in the code, no reference to `specs/` in a comment, no tracked file in `charts/`, `test/`, or `specs/`, and one commit of the S-101 catalogue in the submodule and in `build.zig.zon`. |
| `tclsh tools/zig-retry.tcl ZIG build ARG ...` | Runs a build one more time when the Zig compiler itself crashes (ABRT, SEGV, BUS), and never after a compile error or a failed test. `symbology-test` and `symbology-web` use it. `tclsh tools/test/zig-retry.tcl` tests it. |
| `tclsh tools/changelog.tcl` | Prints the entries of `changes/`. `--check BASE` fails when a change of the code has no entry, and the lander runs it. `--release VERSION DATE` makes the section of a release. `tclsh tools/test/changelog-test.tcl` tests it. |
| `tclsh tools/start.tcl N [-name WHAT-CHANGES] [-kind KIND] [-dir DIR]` | Starts the work on issue N: prints the branches of the issue and its last 3 comments, and makes a worktree from the newest branch `KIND/N-*` or `park/N-*` as it is, else the new branch `KIND/N-WHAT-CHANGES` (`fix` by default) from origin/main. |
| `tclsh tools/land.tcl REF [-dry] [-all]` | The only way to main. Merges a local branch, a commit, or a pushed branch `land/NAME` into origin/main in a temp worktree, runs the checks of the areas of the changed files, and lets GitHub make and sign the merge. Each commit stays as its author signed it. It comments on each issue of the commits. `-dry` with no REF runs the same checks on the current branch, and pushes and comments nothing. `-watch` lands each pushed branch `land/NAME`. `-why FILE` gives the areas and the checks of a file. |

The docs site builds only in CI (`.github/workflows/docs.yml`, with Flight Manual). No local command builds it.

## Rules

1. Do one item at a time. Do what the item says, and stop at its scope.
2. Run `zig build install test` before each commit. The tests must pass.
3. Validate a change of conversion or portrayal on real ENC charts from `ENC_ROOT`, and not only with unit tests.
4. Add no dependency without the approval of the owner.
5. Copy no code from a project with a GPL, LGPL, or AGPL license.
6. Each number in a doc is measured. Give the command, the date, and the machine. A test that did not run is skipped. It is not a pass.
7. Do not change a golden file to make a test pass.
8. Do not name an AI model or an AI vendor in a file or in a commit message.
9. Keep local paths and private data out of the repository. Real chart paths come from arguments or the environment.
10. Do not refer to `specs/` in code comments. Describe the design in the comment.
11. Stop only your own processes, by PID.

## Token use

Use as few tokens as the work permits. These rules apply to your thoughts, to the messages between agents and sessions, and to the tool calls. They do not apply to the text that a person reads: commits, issues, docs, and the report to the user follow WRITING.md.

Thoughts and messages between agents:

- Write in short form: symbols, issue numbers, paths, and key words. Write no full sentences, no greeting, and no summary of what the reader knows.
- State a decision one time. Do not list the options that you do not use.
- A message to an agent has the goal, the scope, the rules that differ from this file, and the form of the report. Point to a file or an issue. Do not copy its text.
- An agent reports one line for each item: the issue, the commit, the state. It reports at the end, or when it cannot continue.

Tool calls:

- Put the commands that do not depend on each other in one call.
- Limit each output: `grep -n` with a pattern, `sed -n A,Bp`, `head`, `tail`, `--json` with `-q`. Do not print a full file or a full log.
- Read only the part of a file that the change needs. Do not read a file again after an edit.
- Send a long build or test to the background with its output in a log file. Read only the last lines of the log.
- Edit with one script for each change. Build and test in the same call.
- Use one worktree for each branch, so that tests of one branch run while you edit the next branch.

Work:

- Reproduce a bug with the smallest chart or call before you read the code.
- Do not start an agent for work of a few tool calls.
- Tell the user only the result, the open decisions, and the failures.

## Commits and lands

- A change that a user can see brings its entry as a new file in `changes/` ([changes/README.md](changes/README.md)). For another change of the code, a commit has a line `No-changelog: REASON`.
- Follow the commit rules in WRITING.md.
- End each commit message with the line `Agent: NAME (ROLE)`, such as `Agent: Drew (architect)`, for the agent that made the change. End each issue, pull request, and comment of an agent with `— NAME, ROLE`. Never name an AI model or its maker, and add no session links. The author of a commit is the agent that made it. The owner, Jeremy Collins, is the co-author of each commit and never the author: the setup of the agent adds that line, so do not type it. No tool is a co-author.
- Stage explicit paths. Never use `git add -A`: `vendor/` has submodules, and `charts/` and `test/` hold large local data.
- Do not push, add a remote, or make a tag, unless the user asks. A branch `land/NAME` and the lander are the exceptions: they are the way to main.
- Start each issue with `tclsh tools/start.tcl N -name WHAT-CHANGES`. Continue the work on origin, never redo it. A branch is named `KIND/NUMBER-WHAT-CHANGES`: the kind `fix`, `feature`, `speed`, `docs`, or `tool`, the number of the issue, and three to six words that say what changes, with no name of an agent and no counter at the end. A second try goes on in the same branch. Push unfinished work to it with a note on the issue. To land, push the same commits as `land/KIND-NUMBER-WHAT-CHANGES`. Branches with older names keep them until they land.
- Open no pull request. Work on a branch in a worktree. Sign each commit with your own key: a commit with no valid signature does not land. Never rebase a commit of another agent, as that takes the signature away.
- Name the issue in each commit: `Refs #N` or `Part of #N` for a part of the work, `Closes #N` for the last part.
- Run `tclsh tools/land.tcl -dry` on the branch first: it runs the checks of the lander on the current branch, and pushes and comments nothing. It takes no place in the queue of the lands, so it never makes a real land wait. Real lands go to main in the order that they started. Then the coordinator lands with `tclsh tools/land.tcl BRANCH`, or a worker pushes the branch as `land/NAME` when the coordinator asks, and `tclsh tools/land.tcl -watch` lands it. The lander merges the branch into main, runs the checks of its areas, and pushes to main only when they pass (the top of `tools/land.tcl` has the steps and the areas). It comments on each issue with the commit, and closes the issues of `Closes #N`. A failed land comments on the issue with the failed checks and keeps the branch.
- Use the shared Zig cache of the repo in each worktree: `~/Projects/.cache/tile57-zig` (`zig build --cache-dir ~/Projects/.cache/tile57-zig`). Do not delete it. The lander prunes it at 30 GB.
