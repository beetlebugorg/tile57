# Issues

An issue is a request, and the owner approves each request before the work starts.

This page is for a person or an AI agent who opens a GitHub issue of tile57 to report a bug, give an idea, or ask a question.

## Before you write

- Search the issues first. If your topic is there, add to it, or link it from yours.
- Give each issue one topic. Two bugs are two issues.
- Pick the form: **Bug**, **Idea**, or **Question**. Each form asks for the facts below.
- Do not report a security problem in an issue. Report it in private, as [SECURITY.md](SECURITY.md) says.

## How to write

- Follow [WRITING.md](WRITING.md): short sentences, one fact each.
- Give facts that a reader can check: a version, a command, an output. Leave out how you feel about the bug and what you did before it.
- Paste text as text. A picture is for a fault of a drawing only, such as a wrong symbol or a wrong color.
- Leave out private data: names of people, user names, host names, paths of your home folder, tokens, and keys. Change them in the logs that you paste.
- Do not post code from a project with a copyleft license. Text and code of an issue can go into the project under the MIT license.

## A bug

The coordinator of the project must run your command and see the fault. Give:

| Field | What to give |
|---|---|
| Version | The line of `tile57 version`, or the commit of your build. |
| System | The OS, its version, and the CPU, such as `Ubuntu 24.04, x86_64` or `macOS 15, arm64`. |
| Install | Where tile57 came from: a release download, Homebrew, a `.deb`, the Go module, the WebAssembly build, or a build of a commit. |
| Chart | The chart or archive that shows the fault, and where it came from, such as `US5MD1MB` from the NOAA ENC download of a date. Give a link to a public chart. Do not attach a chart with a license that forbids it. |
| Command | The exact command line or API call, with its arguments, such as `tile57 png US5MD1MB.pmtiles 14 4686 6268 -o out.png` or `tile57_chart_png(chart, ...)`. |
| Expected | The result that you expect, as text. |
| Got | The result that you got, as text: the output, the status, and the error message. |
| How often | Each time, or how many runs of how many. |

## An idea

The owner decides which ideas the project accepts. Give the facts that help the decision:

| Field | What to give |
|---|---|
| The problem | Who needs it, and what they do today in its place. Start with the problem, then give the solution. |
| The API | The functions, the commands, or the options that you propose, in C, Zig, Go, or the CLI, with one example. |
| What it must not break | The API style of [CLAUDE.md](CLAUDE.md): the pipeline (bake, then compose or render), the families of names, the same outputs on the chart and on the compositor, the status model, and the one rule of memory. Say how the idea keeps these rules. |
| Size | Your guess: a small change, a new call, or a new module. |
| Alternatives | What you tried, and why it does not solve the problem. |

## A question

Say what you read first: the page of the docs, the API reference, or the example. Then ask the question. The answer can become a change of that page.

## What happens next

1. A new issue has the label **needs-triage**. The coordinator of the project reads it and gives it one label:
   - **needs-info**: a fact is missing. The coordinator asks for it in the issue.
   - **ready**: the issue has what the work needs.
   - **duplicate**: another issue has the topic. The coordinator links it and closes the issue.
   - **declined**: the project does not accept it. The coordinator says why and closes the issue.
2. For an issue that is ready, the coordinator writes a summary on the issue: the scope and the checks that show the work is done.
3. The owner approves the summary or not.
4. An agent of the project does the work. The project gives no dates.
