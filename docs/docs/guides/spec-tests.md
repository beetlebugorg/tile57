# Run the spec tests

The spec tests check tile57 against the IHO specifications: the S-101 Portrayal Catalogue, the S-52 Presentation Library (PresLib), and the S-64 ENC test data sets. The test cases are Tcl scripts in the spec suite. The ztcl interpreter runs them.

## Get the spec suite

The spec suite is a repository of its own: `tile57-testsuite`. It holds the cases, the DSL (`lib/spec.tcl`), the cells of the cases (`cells/`), and the contract of an adapter (`ADAPTER.md`). The cases name no engine, so an engine in another language can run them too.

The runner finds the suite in this order:

1. `--suite DIR`.
2. The environment variable `TILE57_SPEC_SUITE`.
3. The folder `spec-suite/` at the root of the repository. This folder is in `.gitignore`.

Clone the suite to `spec-suite/`, or give its folder with one of the first two. With no suite, the runner prints one line and exits with 0. A folder from `--suite` or `TILE57_SPEC_SUITE` that is not there is an error (exit status 2).

## Run the tests

```sh
zig build spec
zig build spec -- --suite ~/tile57-testsuite
zig build spec -- s101pc                  # one folder of the suite
zig build spec -- s101pc/depth-area.tcl --json
```

A FILE or DIR is a path from the working folder, else a path below the suite. With no FILE or DIR, the runner runs each `*.tcl` file of the suite, except the files in the top folders `lib`, `cells`, `lint`, `bin`, and `test`.

The runner prints one line for each case: pass, fail, skip, or n/a, then the suite, the clause, and the title. A summary for each suite comes last. `--json` prints the same results as JSON. The exit status is 1 when a case fails.

- **skip:** the case needs data that is not on the computer.
- **n/a:** the adapter cannot answer the level of the case. This is not a failure.

Only this step fetches and builds ztcl. `zig build`, `zig build test`, and the library do not use it.

## The cell folders

A case names a cell by its file name, for example `cell US5MD1MC.000`. The runner looks for the cell in these folders, in order:

1. `cells/` of the suite.
2. `cells/gen/` of the suite.
3. The data root (below).
4. Each folder of `--cells DIR`. Give `--cells` more than one time for more folders.

The test of the exec adapter in `tools/spec/test/` reads the DSL from the suite. Its cell is a sample chart of the repository:

```sh
zig build spec -- --adapter "exec:tclsh tools/spec/test/fake-adapter.tcl" \
    --build tools/spec/test/fake-build.sh --cells bindings/go/testdata \
    tools/spec/test/exec-cases.tcl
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
| `tools/spec/` | The runner, the `tile57::` Tcl package, the adapters (tile57, exec, and MapLibre), and the test of the exec adapter. |

The runner gives each script no file, channel, network, or process command. The native commands read only the cell folders and the data root. Each script has a limit of compute and memory.
