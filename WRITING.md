# Writing

These rules apply to commit messages, code comments, issues, and the docs (`README.md`, `docs/docs/`).

Say what changed and why. Leave out summaries of the work, reflection on it, and statements of its significance.

## Write for a reader who was not there

A title, a message, an issue, or a page must make sense to a person who has not seen the work. This comes before every other rule here. When a short sentence is not clear, write a longer one.

- **A title says what was wrong or what is new, and where.** A person who reads only the title knows what changed.
- **Name a thing as a user knows it.** The name of a function or of a test goes in the body.
- **Do not hide the subject behind a small verb.** Titles that start with Give, Take, Put, Keep, or Let often say nothing. Fix, Add, Remove, Show, and Speed up say more.
- **Before you publish, read the title alone.** If it is a riddle, write it again.

| Not clear | Clear |
|---|---|
| Take a buoy for the Lab test of a changed picture | Fix a Lab test that no longer saw the picture change |
| Give the handle of a gone widget to the next one | Reuse the handles of deleted widgets, so that long runs do not stop |
| Show the press of a tap between two steps | Fix quick taps that a game missed |

## Avoid these constructions

- Reversals: "Pinned, not changed." State the thing and drop the contrast.
- Dramatic negatives: "And ran nothing."
- Aphorisms and figures of speech.
- Fragments for emphasis. Write the full sentence.
- Personified subjects: "The fix buys us."
- Filler verbs: carries, takes, brings, lands, sits. Use has, is, or goes in. "Land" is correct only for the lander (PROCESS.md).
- Editorial asides: "Worth noting."
- Lists of three built for rhythm.
- Human verbs for code. Code does not know, say, want, decide, or refuse. Name the mechanism.

## Voice

Use US English. Use present tense for what the code does and past tense for what it did. Keep sentences short and active, with one idea in each. Do not use em dashes. Do not join two clauses with a semicolon for effect.

The docs read standalone. Write present-tense statements of what tile57 does. Do not compare with an earlier version: no "now supports" and no "anymore". In the docs, do not use the words "fallible", "seam", or "plain language". Write "call that can fail".

## Names

Use one name for one thing. The project uses these names (CLAUDE.md: The API style):

| Name | Meaning |
|---|---|
| chart | The unit of tile57. An ENC cell is one chart at one compilation scale. |
| cell | Only the vocabulary of the spec: one first-use definition ("a *cell*, in the spec's vocabulary"), the `cell` tile property and other names of the wire format, the `<cell.000>` placeholders and the `cell` and `cells` commands of the CLI, and the internals of the S-57 and geometry modules. |
| ENC | The raw source data of a chart. Do not use "S-57 source", "scan", or "source data" for it. |
| archive | The file that a bake writes for one chart. A chart handle is one open archive. |
| bake | The step that reads a source chart one time and writes its archive. |
| compose | The step that makes one output from many baked archives. The compositor is "many charts in, one chart out". |
| render | The step that makes an output from one chart. |
| the pipeline | Bake, then compose, or bake, then render. |
| family | The first token of a name in the API: a handle (`tile57_chart_`, `tile57_compose_`), a section (`tile57_bake_`, `tile57_enc_`, `tile57_style_`), or bare `tile57_` for the library. |
| an output | What you get: `tile`, `png`, `pdf`, `canvas`, `surface`, or `query`. Do not name an output by how it is made or served (serve, render, build, generate). |
| the implementer | The agent or person that writes the code of a task. |
| the reviewer | The agent or person that checks the work. |

Do not name an AI model or an AI vendor in the repository.

## Commands in the docs

- A command, a function, or an option in a sentence is code: `tile57 bake`, `tile57_chart_open`, `-Doptimize`.
- A placeholder is in capitals: CHART, OUT. The CLI placeholders of a chart file keep their form, such as `<cell.000>`.
- A command line of the shell is a `sh` block with no prompt.
- A command line with its output is a `console` block. Each command starts with `$ `, and each other line is output.
- A note is an alert: `> [!NOTE]` for a fact to know, `> [!WARNING]` for a risk. Do not use `**Note:**` or other labels.

## Code comments

- Describe the design in the comment. Do not refer to a file of `specs/`: that folder is not in git.
- Do not write a path of one machine.

## Commit messages

Keep the subject under 72 characters. Wrap the body at 72. Give what changed and the one fact a reviewer needs. The last line is `Agent: NAME (ROLE)`, for the agent that made the change. Git adds the owner as the co-author by itself. Add no other attribution trailers, no session links, and no references to ignored paths.

## Before you publish

Search for these strings. Justify or remove each hit: `—`, `, not `, `nothing`, `would`, `carries`, `takes`, `worth`, `which is`.

## Scope

Do what the task asks. Ask before you fix an adjacent problem.

## Claims

Write only facts that you checked. If you cannot check a fact, say so in the sentence. Give each number with the command that measured it. A number of five or more digits, and a round number such as 1,000, uses commas between groups of three digits (37,413), never spaces.
