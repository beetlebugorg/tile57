# Changes

Each change that a user can see brings its entry as a new file in this folder, and not in `CHANGELOG.md`. Two branches never change the same file, so their entries never conflict.

```markdown
<!-- area: Safety -->
- **A danger on the edge of safe water has its sign** (#96). tile57 looked at one of the two depths below it. Now the deepest one decides.
```

- Name the file `NUMBER-WORDS.md`: the number of the issue and a few words, such as `96-danger-on-the-edge.md`.
- The first line names the area: `Safety`, `Rules`, `Charts`, `Pictures`, `App`, `API`, `Speed`, `Fixes`, or `Docs`.
- Then one list item: a bold start that says what is new for the user, the issue, and one or two sentences. Say what was wrong and what happens now. Name no function that only the code knows.
- When a program that uses tile57 must change, start the text with "**Breaking:**" and say how.
- When no user can see the change, write no file, and put a line `No-changelog: REASON` in a message of a commit.

`tclsh tools/changelog.tcl` prints the entries. The lander checks that a change of the code has one. The docs site shows them in the section Unreleased, and `tclsh tools/changelog.tcl --release VERSION DATE` makes the section of a release and moves the files to `changes/VERSION/`.
