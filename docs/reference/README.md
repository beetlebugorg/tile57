# The format of the reference

The reference has one entry for each command of the `tile57` program and for each function of the C API. The entries are in the files `docs/reference/*.tcl`. The plugin `docs/fm/reference.tcl` makes a page of each entry at `reference/NAME/` and the index at `reference/`. The key `reference` of `site.fm` puts each entry and each option in the search.

The format follows the reference format of ztcl. A file is a list of declarations. A file can have more than one entry. A line that starts with `#` outside an entry is a comment. The tools read a file as data, and run none of it.

```tcl
command {tile57 cells} {
    group cli:Inspect
    synopsis {tile57 cells SOURCE}
    summary {Prints the metadata of each chart of a chart file or of an ENC_ROOT.}
    description {
        Markdown text.
    }
    argument SOURCE { summary {A chart file (`.000`) or a folder of charts.} }
    example {tile57 cells US5MD1MC.000} {
        US5MD1MC
    }
    error {tile57 cells} {usage: tile57 cells}
    see {{tile57 cell} tile57_enc_charts}
}
```

## The declarations

| Declaration | Count | Value |
|---|---|---|
| `group` | one | The group of the index: `cli:TITLE` for a command, `c:TITLE` for a function. The groups of the index have the order of their first entry. |
| `synopsis` | one or more | One form of the command, or the C prototype of the function. |
| `summary` | one | One sentence: what the command or the function does. |
| `description` | at most one | Markdown text. |
| `argument NAME BODY` | any | An argument. BODY has `summary`. |
| `option NAME BODY` | any | An option of a command. BODY has `summary`, and can have `synopsis` (the option and its value, such as `-o DIR`) and `description`. |
| `returns TEXT` | at most one | The result of a function. |
| `status CODE TEXT` | any | A status of a function, and when the function gives it. |
| `example COMMAND OUTPUT` | any | A command line and lines of its output. OUTPUT can be empty. |
| `error COMMAND MESSAGE` | any | A command line that fails, and the text of its message. |
| `code LANG TEXT` | any | Code that the check does not run, such as C. |
| `see LIST` | at most one | The names of other entries. |

Write the text of an entry from the code, with the rules of the docs: short sentences, active voice, present tense, and placeholders in capitals.

## The checks

```sh
ztcl --allow file,channels,exec --tclsh tools/ref-coverage.tcl
ztcl --allow file,channels,exec --tclsh tools/ref-coverage.tcl -run zig-out/bin/tile57
```

The first command fails when a command of `tools/main.zig`, an `export fn tile57_*` of `src/`, or a function of `include/tile57.h` or `include/tile57_diag.h` has no entry. It also fails when an entry has no command or function, and when an entry has no `group`, `synopsis`, or `summary`.

With `-run`, the check also runs the `example` and `error` lines of each command entry with the given program:

- The examples run in `zig-out/ref-examples/`, in the order of the files and of the entries.
- Before the first example, the check copies the sample chart `bindings/go/testdata/US5MD1MC.000` into the folder, and bakes it to `out/`.
- An `example` passes when the command exits with 0 and each line of OUTPUT is in the output, in order. A line `...` matches any text.
- An `error` passes when MESSAGE is in the output.
