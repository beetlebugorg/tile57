# Contributing

tile57 is built with AI assistance. The most useful contribution is a clear requirement or a prototype of what you want. A patch is welcome too.

A chart engine needs the correct reading of the specs: IHO S-101, S-57, the S-101 Portrayal Catalogue, and the S-52 display. A precise requirement names the rule, the object class, and the expected look of the chart. A screenshot of a wrong portrayal, a small ENC cell that shows a bug, or a sketch of an API gives the intent fast. A person reviews each change for correctness and safety. Each change keeps the rule that the engine is [not for navigation](limitations.md).

## Report a bug

Open a [GitHub issue](https://github.com/beetlebugorg/tile57/issues). For a problem of security, such as a chart file that crashes the reader, write no issue: [SECURITY.md](https://github.com/beetlebugorg/tile57/blob/main/SECURITY.md) gives the private way.

Give these facts:

- **The expected result.** If you can, name the S-52 or S-101 rule, or attach a reference image of the correct portrayal.
- **The actual result.** Attach a screenshot, the PNG, PDF, or ASCII output, or the console output.
- **The steps.** Give the smallest ENC cell, or the name of a public NOAA or IHO cell, and the exact command or call. For example: `tile57 png CELL.000 --view LON,LAT,ZOOM --size WxH -o out.png`.
- **The environment.** Give the OS, the Zig version, native or WebAssembly, and the tile57 version (`tile57 version` or `tile57_version()`).

## Ask for a feature

A new feature starts best as a requirement or a prototype. Describe the result. A good request has these parts:

- **The problem.** What you want to do, and why the engine cannot do it.
- **The behavior.** The output or the API that you expect: a target image, the tiles or the PNG, or a function signature.
- **The spec.** The sections of S-101, S-52, or S-57, or the object classes. If you do not know them, the maintainers find them.
- **Examples.** The input (a cell and a view) and the expected output, with the edge cases.
- **The test.** How to see that it works: a rule that portrays with no error, a render that matches a reference, or a cell that decodes.

A prototype can be a script, a style that you changed by hand, a mock of the API, or an image with marks on the faults.

## Send code

A pull request is welcome:

1. Keep the change small, and give its intent. Link the issue or the requirement.
2. Build and test it: `zig build` and `zig build test` ([Installation](installation.md)).
3. Write the message of the commit and the text of the docs by the rules in [WRITING.md](https://github.com/beetlebugorg/tile57/blob/main/WRITING.md).
4. Expect a review for correctness and safety.

Each change that a user can see brings its entry of the [changelog](../../CHANGELOG.md) as a file in `changes/` ([changes/README.md](https://github.com/beetlebugorg/tile57/blob/main/changes/README.md)).

When a change adds or renames a command of the `tile57` program or a function of the C API, add or change its entry in `docs/reference/`. The check `tools/ref-coverage.tcl` fails when a command or a function has no entry ([docs/reference/README.md](https://github.com/beetlebugorg/tile57/blob/main/docs/reference/README.md)).

## Make a release

The tag is the version. The release build gives it to the library and to the program, so no file has to change for it. A tag must be a semantic version with a `v` before it.

1. Make the section of the version in `CHANGELOG.md` from the entries, and commit it. The release takes its notes from there:

   ```sh
   tclsh tools/changelog.tcl --release 0.5.0 2027-01-15
   ```

2. Tag the commit, and push the tag:

   ```sh
   git tag v0.5.0
   git push origin v0.5.0
   ```

3. When the run waits at the job Publish, sign the draft. This runs on the machine of the owner, on `main`, and asks for the secret key:

   ```sh
   tclsh tools/release/sign.tcl 0.5.0 --dry
   tclsh tools/release/sign.tcl 0.5.0
   ```

   With `--dry`, it does all but the upload. It stops when a file of the draft was not built by the release workflow at the commit of the tag.

4. Approve the run. The last line of the tool has its address.

The workflow `.github/workflows/release.yml` builds for macOS, Linux, and Windows, on x86-64 and arm64. It attaches the archives, the `.deb` files, and `SHA256SUMS` to a draft release, and waits for the approval of the owner in the environment `release`. Then it checks the signature `SHA256SUMS.sig` against the public key in `tools/release/key.txt`, makes the draft public, and updates the Homebrew tap. The environment needs the owner as a required reviewer, and the workflow publishes nothing without one. A tag with a suffix, such as `v0.5.0-rc1`, makes a prerelease and does not change the tap. It needs the signature too. Use such a tag to test the build matrix before the real tag. `scripts/package-release.sh VERSION TARGET` makes the same archive on your machine after `zig build`.

The tap is [beetlebugorg/homebrew-tap](https://github.com/beetlebugorg/homebrew-tap). The release workflow writes its formula. The workflow needs the secret `HOMEBREW_TAP_TOKEN` with write access to the tap. It is a secret of the environment `homebrew`, which admits only the tags `v*`, so a workflow of a branch does not get it.

## The process

1. Open an issue, a requirement, or a prototype.
2. Make the requirement precise with the maintainers on the issue.
3. Write the change. AI can write it, and a person reviews it.
4. Test the change. For a change of the portrayal, compare a render with a reference.
5. Update the page of the docs for the change.
