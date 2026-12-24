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

## Open with who does what

The first words of a sentence name the person or the thing, and what it does. A time, a number, or a promise comes after that, as a plain fact. A sentence that begins with the promise makes the reader wait for what happens. This rule is for all text: docs, messages, issues, and what we say to each other.

| Not | But |
|---|---|
| In five minutes, you run a script. | Here you run your first script. It takes about five minutes. |
| With one command, you have a chart. | `tile57 bake` makes the chart. |
| After three rounds and 40 tests, it is done. | The repair is done. It took three rounds. |

A condition, a place, or a step may stand first, when the sentence is only true there: "If the build stops, read the last line." "In a table, leave the reason out." An instruction or a title begins with its verb. A true story may set its scene one time: "One evening, all buoys were gone."

## Avoid these constructions

- Reversals: "Pinned, not changed." State the thing and drop the contrast.
- Dramatic negatives: "And ran nothing."
- Aphorisms and figures of speech.
- Fragments for emphasis. Write the full sentence.
- Personified subjects: "The fix buys us."
- Filler verbs: carries, takes, brings, lands, sits. Use has, is, or goes in. "Takes" is correct for time: "It takes five minutes." "Land" is correct only for the lander (PROCESS.md).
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

## The voice of a guide

A guide is a page that somebody reads from top to bottom: a quick start, a lesson, a how-to, or the first part of a module page. Write it as you would explain it to a colleague who sits beside you.

- **Begin with the reader and the reason.** One or two sentences say what the reader can do after this page, or what goes wrong without it. The command comes after that.
- **Say "you".** The reader does things, and the page helps.
- **One idea in a paragraph, two to four sentences.** Then a blank line, an example, or a new heading.
- **A heading says what the reader gets.** "Stop a script that runs forever" says more than "Set limits".
- **Explain why, one time.** A rule with its reason stays in the memory. A rule without one gets forgotten, or broken.
- **Tell what really happened, when it helps.** One true, short story explains a rule better than three paragraphs. Never make one up. A story is in the past tense, and it may tell of an old fault. The rest of the page says what is true today.
- **Say what does not work, in the same calm voice.** A limit that stands in the text costs a minute. One that the reader finds alone costs an evening.
- **Stop when it is said.** No summary at the end, no "happy coding", and no praise of the product.

A guide may use a picture in words when it makes something clear, at most one on a page. It may end a part with one short sentence, if it is true and says something new. "Avoid these constructions" holds for the rest.

**What this does not change:** a reference page, a table, an error text, and a commit message stay plain and exact. A person who looks up an option wants the option. Each fact, number, and example of a page stays correct when its voice changes, and the checks of the examples run again.

## Commit messages

Keep the subject under 72 characters. Wrap the body at 72. Give what changed and the one fact a reviewer needs. The last line is `Agent: NAME (ROLE)`, for the agent that made the change. Git adds the owner as the co-author by itself. Add no other attribution trailers, no session links, and no references to ignored paths.

## Before you publish

Search for these strings. Justify or remove each hit: `—`, `, not `, `nothing`, `would`, `carries`, `takes`, `worth`, `which is`.

## Scope

Do what the task asks. Ask before you fix an adjacent problem.

## Claims

Write only facts that you checked. If you cannot check a fact, say so in the sentence. Give each number with the command that measured it. A number of five or more digits, and a round number such as 1,000, uses commas between groups of three digits (37,413), never spaces.
