# Run the spec tests

The spec tests check tile57 against the IHO specifications: the S-101 Portrayal Catalogue, the S-52 Presentation Library (PresLib), and the S-64 ENC test data sets. The test cases are Tcl scripts in the spec suite. The ztcl interpreter runs them.

## Get the spec suite

The spec suite is a repository of its own: `tile57-testsuite`. It holds the cases, the DSL (`lib/spec.tcl`), the cells of the cases (`cells/`), and the contract of an adapter (`ADAPTER.md`). The cases name no engine, so an engine in another language can run them too.

The runner finds the suite in this order:

1. `--suite DIR`.
2. The environment variable `TILE57_SPEC_SUITE`.
3. The folder `spec-suite/` at the root of the repository. This folder is in `.gitignore`.

Clone the suite to `spec-suite/`, or give its folder with one of the first two. With no suite and no FILE or DIR, the runner prints one line and exits with 0. A FILE or DIR with no suite is an error (exit status 2), because the cases need the DSL of the suite. A folder from `--suite` or `TILE57_SPEC_SUITE` that is not there is also an error.

## Run the tests

```sh
zig build spec
zig build spec -- --suite ~/tile57-testsuite
zig build spec -- s101pc                  # one folder of the suite
zig build spec -- s101pc/depth-area.tcl --json
```

A FILE or DIR is a path from the working folder, else a path below the suite. With no FILE or DIR, the runner runs each `*.tcl` file of the suite, except the files in the top folders `lib`, `cells`, `lint`, `bin`, and `test`.

The runner prints one line for each case: pass, fail, skip, or n/a, then the suite, the clause, and the title. A summary for each suite comes last. `--json` prints the same results as JSON (below).

- **skip:** the case needs data that is not on the computer.
- **n/a:** the adapter cannot answer the level of the case. This is not a failure.

The working folder does not change the result. The runner has its adapter files in the program, and a relative FILE, DIR, `--suite`, or `--cells` path is from the working folder.

The exit status:

| Status | Meaning |
|---|---|
| 0 | Each case passed, skipped, or was n/a. Also a run with no suite and no FILE or DIR. |
| 1 | A case failed. |
| 2 | The run stopped: a bad option, a FILE or DIR with no suite, a file of the DSL or a case file that does not load, or a run with no case ("no case ran"). The runner prints one line on stderr. |

A case file does not load when the runner cannot read it, or when its script gives an error outside a case.

## The JSON report

`--json` prints one object with the keys `results`, `suites`, and `failed`. Each entry of `results` is one case:

| Key | Value |
|---|---|
| `file` | The case file. |
| `suite`, `clause`, `title` | The suite, the clause, and the title of the case. |
| `status` | `pass`, `fail`, `skip`, or `na`. |
| `message` | The message of the case, or an empty string. |
| `id` | The `-id` of the case, or an empty string. |
| `area` | The `-area` of the case (a letter from A to L), or an empty string. |
| `level` | `data`, `portrayal`, or `pixels`. |
| `source`, `requires` | The `-source` and `-requires` lists of the case. |
| `cell` | The name of the last cell that the case built, or an empty string. |
| `at` | The last position that the case asked, `[LON, LAT]`, or `null`. |
| `scale` | The scale denominator of the last question, or `null`. |
| `mariner` | The mariner settings of the case, as an object. |
| `ms` | The time of the case, in milliseconds. |
| `unchecked` | The item fields that the case selected on and that the adapter does not fill. A pass with a field in this list is a weak pass. |

Each entry of `suites` has the counts of one suite: `pass`, `fail`, `skip`, `na`, and `unchecked` (the passes with an unchecked field).

## The pages of the results

The site has the results as pages: a summary, pictures of real charts, and a list of all checks. One script makes them from the JSON report:

```sh
zig build spec -- --json > report.json
tclsh tools/spec-page.tcl make report.json docs/static/conformance \
    -commit HEAD -suite SUITE_COMMIT -date YYYY-MM-DD
```

The pages show no test and no chart of the suite. The top of `tools/spec-page.tcl` has the format of `results.json`. When a new check fails, write its reason in `tools/conformance/notes.json`, and run the script again. The script prints each clause that `tools/conformance/rules.txt` does not have.

### The page of one check

Each check has a page of its own, `conformance/check/ID.html`. The docs build makes these pages, and they are not in git. To see them on your computer, get the signs of the catalogue one time, and run the script:

```sh
git submodule update --init vendor/S-101_Portrayal-Catalogue
tclsh tools/spec-page.tcl checks docs/static/conformance
```

A page always has the title, the rule, the result, the cause of a failure, and the history. Two more files make it better:

- **The picture:** `docs/static/conformance/shots/ID.webp`. It is 4 wide to 3 high, such as 960 by 720 pixels, and the place that the check looks at is in the middle. The page draws a ring there. tile57 draws the picture at the place, the scale, and the settings of the check.
- **The words:** the entry of the ID in `tools/conformance/looks.json`. Each key is optional.

| Key | Value |
|---|---|
| `says` | The title in plain words, when the title of the suite has the name of a sign or of a color. |
| `chart` | What the chart of the picture has. It is also the text for a reader who does not see the picture. |
| `must` | What must be there: a list of things. |
| `not` | What must not be there: a list of things. |
| `ship` | The settings of the ship: `[["Safety contour", "10 m"]]`. |
| `order` | For a check of the order of the drawing: `[["With the radar on", "over the radar picture"]]`. |

A thing has a `name` in words. `sign` is the name of a sign in the catalogue, such as `ISODGR01`, and the page draws it. `line` is the color of a line, such as `CHBLK`. `note` is a detail, such as `Group 34050`. Give `wrong` the value 1 when tile57 fails on this thing.

The words never give the result. The page says "It is there" only when the last run says that the check passes. When a check fails, the page marks only the things with `wrong`.

### The pictures of the checks

A check that draws a chart can have a picture. The pictures are too large for git: they are in one archive at the release `conformance-data`, and `docs/static/conformance/pictures.txt` has its hash. To add the pictures of a run:

1. Make the pages with `tools/spec-page.tcl make`.
2. Draw one WebP picture for each check with the same build of tile57, all of one size. The name of a file is `ID.webp`, with the `id` of the check in `results.json`.
3. Make the archive and the list:

   ```sh
   tclsh tools/check-pictures.tcl pack PICTURES -commit HEAD_SHA
   ```

4. Put the archive at the release. `pack` prints the command.
5. Commit `pictures.txt` and `results.json`.

The docs workflow gets the archive, checks the hash, and writes the pictures to the site. The lander stops a change of the list when the archive is not at the release, or when `results.json` and the list differ.

## The adapters

An adapter connects the cases to one system under test. The contract of an adapter is `ADAPTER.md` of the suite. The runner has three adapters:

- `--adapter tile57`: tile57 in the same process. This is the default.
- `--adapter exec:CMD`: a program in another process. The runner starts CMD with the shell, makes the handshake, and sends each verb to it as one JSON line.
- `--adapter maplibre`: MapLibre output from any pipeline. Build the runner with `-Dspec-maplibre`.

An external adapter (exec or maplibre) can need a separate build program. Give it with `--build CMD`. The runner runs `CMD CELL OUTDIR` once for each cell and mariner settings.

With no `--build`, the MapLibre adapter bakes the cell and writes the style with the tile57 CLI. The environment variable `TILE57` names the CLI. When `TILE57` is not set, the runner uses the `tile57` program in the folder of the runner program when it is there, else `zig-out/bin/tile57`.

```sh
zig build install
zig build spec -Dspec-maplibre -- --adapter maplibre
```

### The time limit of an adapter program

An adapter program has 30 seconds for each response. Give another limit with `--timeout SECONDS`. When the program gives no response in the limit, or when it stops, the case fails and the runner stops the program. Each later case of the same file fails with the message "the adapter program stopped". The runner starts the program again for the next file.

### The contract version

Each adapter gives the number of its contract. The tile57 and MapLibre adapters give 1. The exec adapter gives the key `contract` of the handshake, or 1 when the handshake has no `contract`. When the number is not 1, each case fails with the message of `ADAPTER.md`.

Only this step fetches and builds ztcl. `zig build`, `zig build test`, and the library do not use it.

## The cell folders

A case names a cell by its file name, for example `cell US5MD1MC.000`. The runner looks for the cell in these folders, in order:

1. `cells/` of the suite.
2. `cells/gen/` of the suite.
3. The data root (below).
4. Each folder of `--cells DIR`. Give `--cells` more than one time for more folders.

## The tests of the runner

The tests of the runner are in `tools/spec/test/`. They read the DSL from the suite, so each one needs a suite.

The test of the exec adapter has a fake adapter program that answers from fixed data, a fake build program, and the cases. Its cell is a sample chart of the repository:

```sh
zig build spec -- --adapter "exec:tclsh tools/spec/test/fake-adapter.tcl" \
    --build tools/spec/test/fake-build.sh --cells bindings/go/testdata \
    tools/spec/test/exec-cases.tcl
```

The test of the hook `spec::_write` writes small charts from cell descriptions:

```sh
zig build spec -- tools/spec/test/write-cases.tcl
```

`runner-test.tcl` runs the runner program as a child process from a temp folder. It checks the exit status, the output, the time limit of an adapter program, the contract check, and the JSON report. Give it the runner program and the suite:

```sh
tclsh tools/spec/test/runner-test.tcl RUNNER SUITE
```

## The IHO test data

The cases with the cells of the suite need no other data. The cases with IHO data need a local copy. The IHO data is not in the repository.

1. Make one folder for the data, for example `~/spec-data`.
2. Set `TILE57_SPEC_DATA` to that folder, or give `--data DIR` to the runner.
3. Put the data in these folders below it:

| Folder | What goes in it |
|---|---|
| `s64/` | The S-64 ENC test data sets from the IHO. Unzip the download in `s64/`, so that its `ENC_ROOT` folder is `s64/ENC_ROOT`. |
| `preslib/` | The digital files of the S-52 PresLib, with the Chart 1 cells. Unzip the download in `preslib/`. |
| `reference/` | The reference pictures. Make one folder for each suite, for example `reference/S-52/`. |

The result is this tree:

```text
~/spec-data/
├── s64/
│   └── ENC_ROOT/
│       └── ...           (the test cells of S-64)
├── preslib/
│   └── ...               (the PresLib digital files)
└── reference/
    └── S-52/
        └── ...           (one PNG for each reference plot)
```

A case that needs data names its path below the data root, for example `needs s64/ENC_ROOT`. When the path is not there, the runner reports `skip: needs s64/ENC_ROOT`.

The folder `spec-data/` at the root of the repository is in `.gitignore`. Use it when you want the data next to the code.

## The parts

| Where | What it has |
|---|---|
| The suite | The test cases, the DSL (`lib/spec.tcl`), the cells of the cases (`cells/`), and the contract of an adapter (`ADAPTER.md`). These name no engine. |
| `tools/spec/` | The runner, the adapters (tile57, exec, and MapLibre), and the tests of the runner. |
| `bindings/tcl/` | The `tile57::` Tcl package. |

The runner gives each script no file, channel, network, or process command. The native commands read only the cell folders and the data root. Each script has a limit of compute and memory.
