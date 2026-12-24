# Development process

There are no pull requests. In this page, a PR is a branch of one change, and a merge is a land: `tclsh tools/land.tcl BRANCH`, or a push of the branch as `land/NAME` for the lander of the host (AGENTS.md: Commits and lands).

This page is the work model of the project. One coordinator and two workers do the work. Each of them is an AI session, and each runs on Linux. The owner sets the goals and makes the decisions.

The model has two aims: `main` stays correct, and the work goes in at a steady pace. Quality comes before the count of changes.

## Roles

| Role | Count | Model | Machine |
|---|---|---|---|
| Owner | 1 | a person | any |
| Coordinator | 1 | the most capable model | Linux |
| Worker | 2 | a cheaper model | Linux |

### The owner

- Gives the goals, the order of the work, and the release plan.
- Makes each decision that changes the design, the public API, the security rules, or the public text of the project.
- Approves each install, each use of a signing key, and each release tag.

### The coordinator

- Starts the two workers, and gives each one a goal, a worktree, and a branch.
- Plans the work. It splits a goal into items that do not depend on each other, and gives each item to one worker.
- Owns the issues: it files them, labels them, removes duplicates, and closes them.
- Owns the review. It reads each PR, tests it, and asks for changes.
- Lands. No other role lands a PR.
- Owns the releases: the version, the notes, and the tag.
- Fixes `main` first when a check of `main` fails.
- Writes a PR itself only when no PR waits for a test or a land. The land of the open PRs comes first.

### A worker

- Takes items from the coordinator, and continues with the next item without a wait.
- Works only in its own worktree and on its own branch.
- Tests each change before it reports: `tclsh tools/land.tcl -dry` on its branch. A change of conversion or portrayal also gets a check on real ENC charts (`ENC_ROOT`).
- Makes one small PR for each item, and at most one PR in each hour. It stacks a PR on an open PR only when the code needs it.
- Uses the rest of the hour for tests, docs, and the review of the PRs of the other worker.
- Merges main into its branch when the coordinator asks, and signs that merge.
- Does not push to `main`, does not land, and does not close an issue.

## The pace

The work is slow and steady.

- A worker makes at most one PR in each hour. With two workers and the coordinator, at most three new PRs arrive in an hour.
- In each hour the coordinator tests and lands each open PR that is ready.
- The limit keeps the queue short and the cost of the work steady.
- A PR that is not ready stays open for the next hour. No land is done in a hurry.

## The loop

1. A worker commits a PR on its branch and sends one line to the coordinator.
2. The coordinator collects the open PRs that are ready.
3. The coordinator merges them into `main` in one test tree and runs `tclsh tools/land.tcl -dry` on that tree.
4. If a check fails, the coordinator finds the PR that causes the failure, removes it from the tree, and tells its worker.
5. The coordinator checks that the head of each PR did not move during the test.
6. Each change lands with `tclsh tools/land.tcl BRANCH`, or with a branch `land/NAME` for `tclsh tools/land.tcl -watch`. The lander merges it into `main`, runs the checks, and lets GitHub make and sign that merge. Each commit stays as its author signed it, and one with no valid signature does not land. Then the lander moves `main` to the merge, and comments on its issues.
7. Real lands wait in a queue and go to main in the order that they started. A dry run does not wait in the queue.
8. The workers continue to work during steps 2 to 7. A PR that arrives during a test goes into the next tree.

One test tree for several PRs is the key step. The checks run one time for the set, and they also test the PRs together.

## Rules of the coordinator

- Test before each land. A check that CI runs must also be in the lander (`tools/land.tcl`).
- Show a visual change to the owner before the land: a change of the portrayal, the style, the docs site, or the demo.
- Compare the head of a PR before and after the test.
- State in the report what ran and what did not run, for example "The Go tests did not run here."
- Do not do an action for a worker that the permission check of that worker denied. Ask the owner.
- Keep an idea of the owner private until the owner asks for an issue or a page.
- Keep security findings private, as SECURITY.md says.

## Messages

Messages between sessions and thoughts use the short form of the section "Token use" in AGENTS.md.

- A message to a worker has the goal, the scope, the rules that differ from AGENTS.md, and the form of the report.
- A report has one line for each item: the branch, the commit, the state, and the checks that ran.
- Point to a file, an issue, or a commit. Do not copy its text.
- The text that a person reads follows WRITING.md: commits, issues, docs, and the report to the owner.

## Limits of a machine

- The coordinator starts the two workers. A worker starts no other agent.
- Keep scripts, logs, and worktrees out of the shared folders of the machine. Remove a worktree when its PR lands.
- Run each build and test under a memory cap (AGENTS.md: Commands).
- Stop the other jobs before a benchmark. Record the load with each number.
- Stop only your own processes, by PID.

## Releases

A release is a tag `vX.Y.Z` on `main`. The owner decides when a release comes out.

1. The coordinator names a commit of `main` with a green CI run as the release candidate.
2. The coordinator writes the notes of the release and sets the version.
3. The owner approves the tag, and the coordinator pushes it.
4. `.github/workflows/release.yml` builds each target with `zig build -Dtarget=TARGET -Doptimize=fast -Dversion=VERSION`, and `scripts/package-release.sh` packs the archive and the `.deb` of each target into `dist/`. The workflow publishes the archives with `SHA256SUMS`, and updates the Homebrew tap.
5. The coordinator checks the packages of the release.
6. The workers do not stop for a release.
