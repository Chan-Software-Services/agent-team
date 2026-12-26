---
name: delete-comment
description: Delete the code comments under a path, keeping what matters as a queue item, an ADR or a name. Use for a comment cleanup, or when comment-check says a file holds more comment lines than its baseline allows.
argument-hint: "<path>"
---

# Delete comment

`/delete-comment <path>`

`<path>` is a file or a directory, from the repository root.
`<base>` below is the branch your PR targets, as `origin/<branch>`; your brief names it.

## 1. List the comments

Run `comment-check list <path> --json`.
Where `comment-check` is not on `PATH`, stop and report that it is missing: never list, count or lower by hand.
Its comments, docstrings among them, are your whole worklist, each at its `path` and `start_line`.
It has already left out the functional ones, such as shebangs, license headers and lint directives.
Adjacent line comments that make one point are one comment: sort them once, at the first one's line.
A line on stderr names a file it could not read, whose comments the list lacks: fix what it names and list again.

Done when the command exits 0.

## 2. Sort each comment into one kind

Read the code each comment sits on, and search the repository for what it names.

- **Tautology** - it repeats what the code already shows.
- **Stale** - it refers to code or behaviour that no longer holds.
- **Excuse** - it lets a hack stand, a `TODO` among them.
- **Decision record** - it documents an important, non-obvious decision, one that someone changing the code would undo without it.

A comment you cannot sort, or that the program itself reads (a docstring printed as help text), stays where it is, and its row says `left: <why>`.

Done when every comment in the list has one kind or its `left: <why>`.

## 3. Act on each kind

### Tautology or Stale

Delete it.

### Excuse

Delete it, and write what it admitted as a queue item file, `.scratch/task/queue-items/<slug>.md`: one per excuse, or one per file where they cluster.
`team-close` proposes it to the queue from there when the task closes, as `<project>-t<n>-item-<slug>`, so it is never a GitHub issue.
The comment is gone once you are done, so the item says everything a builder needs to find the hack and fix it.

```markdown
---
summary: <one line saying what to fix>
project: <the project's name, as your brief gives it>
priority: <1 it fails now, 2 clear payoff, 3 follow-up, the usual one, 4 someday>
size: <S one small PR, M two to five tickets, L several phases>
---
# <title>

<the file and symbol, what the code does now, what the comment said, and what fixing it takes>
```

### Decision record

Move what it knows to where the next change will meet it, then delete it.

- Where it says where a constant's value comes from, put the source into the constant's name, or make the bare value a named constant.
  The name carries it; no tag or marker excuses a comment.
- Otherwise write it as an ADR in the ADR directory: the one `adr_dir` names in `comment-check.toml`, or else the one the repository already keeps, such as `docs/adr/`.
  Follow that directory's `README.md`: its format, how it names a new ADR and its index, when the README asks for a row.
  The ADR's `describes` names what the decision governs: a file, a directory ending `/`, or `<file>#<symbol>` (dotted for a nested one).
  An ADR that already records the decision takes the new `describes` entry instead.
- In a repository with no ADR directory, leave the comment, `left: no ADR directory`.

Done when every Tautology, Stale and Excuse comment is gone from its file, each Excuse is in a queue item file, and each Decision record is in a name or an ADR, or left with its `left: <why>`.

## 4. Lower the baseline

```
comment-check baseline --base <base>
comment-check check --base <base>
```

The first lowers each file's count to what it holds now, and the second must pass.
Each line a refusal or a failing check prints names a file and what is wrong with it: take new comment lines out of a file that holds more comment lines than it may, and point an ADR's `describes` at a path or symbol that exists.
A line that says your branch is behind `<base>` asks for no deletion: merge `<base>` into your branch.
Fix every line, then run both again.
Then run the project's tests for each file you touched, as your brief says.

Done when `check` exits 0 and those tests pass.

## 5. Write the table

Append to `.scratch/task/comment-table.md`, writing the header when the file is new:

```markdown
| Comment | First line | Kind | Went to |
|---|---|---|---|
| <path>:<line> | <the comment's first line> | <kind> | <where it went> |
```

`<path>:<line>` is its place in step 1's list, and a `|` in its first line is written `\|`.
`<where it went>` is `deleted`, the queue item's file, the ADR's path, or the constant's name.
A comment you left in place has `left: <why>` there, and `-` as its kind when you could not sort it.
The table goes into the task's PR body, where the reviewer checks each kind.

Done when every line of step 1's list falls under one row, a comment of several lines under the row at its first.

## Never

- Never add a comment; what the code has to say goes into its names, types and tests, or an ADR.
- Never raise or hand-edit the baseline; `comment-check baseline` alone writes `comment-check-baseline.json`.
- Never call a comment functional by your own judgment, or touch the checker's allowlist; what the list shows counts, and one you cannot remove is `left: <why>`.
