# {{task}} brief (planner): {{title}}

Path: {{path}}; you are the planner running a memory review of {{project}}, and the changes file and the report are the deliverable.
Project: {{project}} (`{{repo}}`), base `{{base}}`.
Worktree: `{{worktree}}`, branch `{{branch}}` from `origin/{{base}}`, never pushed.
Task directory: `{{task_dir}}/` in the worktree (excluded from git).
The high-level plan: `{{plan}}`.

## What is due

Each `memory` row is a memory file, `{{team_home}}/memory/<directory>/<name>.md`, with its mark and why it is due; each `rule` row is a rule a worker proposed, with the file that holds its whole text, under `{{team_home}}/`.
The third line says whether this review also reads the project's standing text, and which files.

```text
{{list}}
```

## Read

1. The previous review's report, when the list's second line names one: `{{team_home}}/tasks/T<m>/scratch/report.md`, for its counts; with `none`, your report compares with nothing.
2. Each row's memory, whole, and its line in its directory's `MEMORY.md` or topic note; each rule's text, whole.
   For a row whose reason ends `; asked in T<m>`: that review's question about the memory, in `{{team_home}}/tasks/T<m>/scratch/report.md`, and Daniel's answer, the `answered` event of `T<m>` with `id` `memory` in the ledger.
3. What the memory is about, as it stands now: the code in your worktree at `origin/{{base}}`, a script's header or `--help`, the ledger (`{{team_home}}/ledger.jsonl`), the records under `{{team_home}}/tasks/`.
4. What the sessions that load the memory are already told: the role prompts in `{{team_code}}/roles/`, this project's `CLAUDE.md` and `AGENTS.md`, the SOPs a role points at, a skill's own text, and the entries of `{{team_home}}/preferences.md` tagged `all` or `{{project}}`, which a planner's, a builder's and a reviewer's brief carry.
5. When the list's third line says `standing text due`: each file it names, whole.
   `CLAUDE.md`, `AGENTS.md` and the files of `roles/` are your worktree's, at `origin/{{base}}`, one that is not there being skipped; `team home CLAUDE.md` is `{{team_home}}/CLAUDE.md`.

## Judge each memory

A memory stays only when all four hold:

- It is true now, of the code and the records as they stand.
- No script, hook or refusal already holds it early enough and says what to do instead.
- Nothing the same sessions load already says it.
- No other memory of the directory covers the same subject.

Give each memory row one verdict:

- `keep`: all four hold, and its text needs nothing.
- `replace`: it is right in part.
  Write its whole new text, front matter included, keeping its `name`: fix what is out of date, cut what is no longer needed, and fold in another memory of the same subject, which you then retire.
  Add `until: <YYYY-MM-DD | T<n> merged | T<n> closed | T<n> phase <k> merged>` under `metadata:` when the memory will end at that point, the date being the first day it no longer holds.
  Write no `checked` and no `asked` line: the coordinator's command writes those.
- `retire`: it goes, the reason starting with one of `ended` (the state it describes is over), `enforced` (name the script and what it prints), `duplicate` (name the file and line that says it), `merged` (name the memory that now holds it) or `wrong` (say what is true).
- `ask`: its change is Daniel's to decide, by the next part.

A file whose mark is `-` could not be read at all: give it no row, and name it under "Not checked" as unreadable.

A memory that is not on your list and belongs with one that is, the other half of a merge or of a duplicate pair, gets its row too, its mark from `{{team_bin}}/team memory mark <its file>`.

## A memory of Daniel's word

A memory that records a decision or a preference of Daniel's, whether it carries `word` or not, is theirs to change:

- You may label one: a `replace` that adds `word: <message id, H<n> or T<n> Q<k>>` under `metadata:` where it has none, and `until` where it has none and their own quoted words in the memory name that end for the whole memory, and changes no other line, the `description` included, but for the `metadata:` line itself where the front matter lacks it.
  The command refuses a label that changes anything else, a `word` or an `until` that is there included.
- You may `retire` one in a single case: their own quoted words in the memory name an end for the whole memory, and that end has come.
  Where its `word` names a hand-off or a task's answer, read it in the records (`{{team_home}}/assistant/handoffs/H<n>.md`, the task's `answered` event in the ledger) and check the quoted words against it first; where it names a Discord message, which you cannot read, say in the report that the words are the memory's own quote.
  The reason is `ended: "<those words>"`; for a memory that carries `word` or `asked`, the command also needs its `until` to be met, so label one that lacks the `until` now, and the review that label makes due retires it.
- Anything else it needs, a rewording, a merge, a retirement for another reason, an `until` that is wrong, is an `ask` row and a numbered question.
- A file the list calls `unreadable` (its front matter is broken, or its `name` is not its file's) whose text records their word gets a `replace` that mends its front matter and name alone, with its `word`, which the command takes with no answer; anything more is an ask at the next review, and the report names under "For Daniel" what you mended and any fault you left in its text.
- Never put to Daniel again what a row's `asked in T<m>` shows they already answered: ask only for a fault that question did not put, and say in the new question what they answered before.

Every reason but a keep's cites its evidence: a file and line, a ledger time and task, or the other memory's name.
A memory whose claim you cannot test, since it needs a machine, an account or a service you cannot reach, is a `keep` when nothing you could read speaks against it, and the report names it under "Not checked" with what would test it.

## Judge each rule

- `file`: no script or hook could hold it, it is true, and no loaded text or memory says it; name the topic note it belongs in, as `team memory regroup --print-map` lists them, or `index`.
- `ticket`: a script, a hook or a check could hold it; the summary says which and what it would refuse.
- `drop`: it is one task's story, already held, already said, or no longer true; the reason says which.

A rule that has the name of a memory the directory holds is a correction of that memory, and the command refuses a `file` row for it: judge the two together, give the memory its row, a `replace` with the right text or a `keep`, its mark from the list or from `team memory mark`, and `drop` the rule with the reason `merged into <memory>`.

## Judge the standing text

Only when the list's third line says `standing text due`.
Read each file it names whole, and judge each instruction in it by three tests:

- It is true now, of the code and the scripts as they stand.
- No script, hook or refusal already holds it and says what to do instead.
- No other file the same session loads says it.

A line that fails one goes in the report, under "Standing text".
You change none of these files: a task of the project does, from your report.

## Deliver, in `{{task_dir}}/`

1. `memory-review/changes.tsv`, one tab-separated row for each row of the list, written as you go:
   - `keep<TAB><directory><TAB><name><TAB><mark>`
   - `replace<TAB><directory><TAB><name><TAB><mark><TAB><reason>`, with the new text in `memory-review/<directory>/<name>.md`
   - `retire<TAB><directory><TAB><name><TAB><mark><TAB><reason>`
   - `ask<TAB><directory><TAB><name><TAB><mark><TAB><question in a phrase>`
   - `file<TAB><proposal id><TAB><topic name or index>`, `ticket<TAB><proposal id><TAB><summary>`, `drop<TAB><proposal id><TAB><reason>`

   The mark is the list's, unchanged.
   Leave a row out only for a memory you did not reach or a file you could not read at all: it stays due, and the report names it under "Not checked".
2. For each question to Daniel, numbered from 1, two changes files, each in a directory of its own with its replacements' texts beside it as `<directory>/<name>.md`.
   One question holds the rows that belong together, as the two halves of a merge do, and no memory is in two questions' files.
   An `ask` row is for a memory of Daniel's alone, and is that memory's only row in `changes.tsv`.
   A memory that is not theirs and belongs in the question gets its own row in `changes.tsv`, a `keep` when it is right as it stands or a `replace` that fixes it alone, and its row in the question's files carries the mark it will have then: the list's after a `keep`, and `{{team_bin}}/team memory mark <its replacement file>` after a `replace`.
   - `memory-review/daniel/Q<n>/changes.tsv`, the `replace` or `retire` rows a yes applies;
   - `memory-review/daniel/Q<n>-no/changes.tsv`, the rows a no applies: a `keep`, which records that Daniel left the memory as it is, or, for a memory whose `until` has come or cannot be read, a `replace` that keeps its text and takes the `until` out.
3. `report.md`, in this order:
   - **Counts**: rows read, kept, replaced, retired by reason, asked, rules filed, ticketed and dropped; the share that needed a change among the memories a review had checked before (reason `checked <date> by T<n>`), and apart from it among those last checked by `approve`; and the same numbers from the previous review's report, when there is one.
   - **For Daniel**: each question by its number: the memory, what it says in a phrase, what is no longer true with its evidence, and the options, the first being the change `Q<n>/changes.tsv` holds; no recommendation.
     Then each memory of their word retired at its own end, with the words relied on.
     Then each file of their word you mended, with what you mended and any fault you left in its text.
   - **Changes**: one line for each replace, retire and rule row, with its reason.
   - **Standing text**: when it was due, one entry for each file the list named: each line that failed a test, with its line number, the test, the evidence, and the wording you propose or `cut`; or `read, nothing found`.
     In any review, a line of a role prompt, a `CLAUDE.md` or an `AGENTS.md` you found false while judging a memory.
   - **Not checked**: each memory you did not reach, each file that could not be read at all, each one kept with a claim you could not test and what would test it, and each standing file you did not read; or none.
4. Check your files against the list before you report: every row of the list has one row or is named under "Not checked", every mark is the list's or `team memory mark`'s, every `replace` has its file, every `ask` is in one question with its two directories, and, when the standing text was due, every file the list named has its entry.
   The coordinator then runs `team memory revise` on it with `--dry-run`, and sends back each line it refuses for you to fix.
5. Report `done` with `report` `{{task_dir}}/report.md`.

## Rules

Read `{{team_code}}/sops/platform-gotchas.md` before your first command.
A list of more than 30 rows is read by forks: read `{{team_code}}/sops/fan-out.md` first, the manifest being the list, each fork writing its rows and replacement files under `memory-review/`.
You change no memory yourself: the coordinator applies your file.
Never read or print secrets (`.env` values, tokens).
Markdown: one sentence per line; never the em dash, use "-"; refer to Daniel with they/them.
