# Run the spec tests

The spec tests check tile57 against the IHO specifications: the S-101 Portrayal Catalogue, the S-52 Presentation Library (PresLib), and the S-64 ENC test data sets. The test cases are Tcl scripts in `spec/`. The ztcl interpreter runs them.

## Run the tests

```sh
zig build spec
zig build spec -- spec/s101pc            # one folder
zig build spec -- spec/s101pc/depth-area.tcl --json
```

The runner prints one line for each case: pass, fail, skip, or n/a, then the suite, the clause, and the title. A summary for each suite comes last. `--json` prints the same results as JSON. The exit status is 1 when a case fails.

- **skip:** the case needs data that is not on the computer.
- **n/a:** the adapter cannot answer the level of the case. This is not a failure.

Only this step fetches and builds ztcl. `zig build`, `zig build test`, and the library do not use it.

## The IHO test data

The cases with the sample charts of the repository need no other data. The cases with IHO data need a local copy. The IHO data is not in the repository.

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

| Folder | What it has |
|---|---|
| `spec/` | The test cases, the DSL (`spec/lib/spec.tcl`), and the contract of an adapter (`spec/ADAPTER.md`). These name no engine. |
| `tools/spec/` | The runner, the `tile57::` Tcl package, and the tile57 adapter. |

The runner gives each script no file, channel, network, or process command. The native commands read only the sample chart folders and the data root. Each script has a limit of compute and memory.
