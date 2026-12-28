---
name: visual-pass
description: Run Conventioner's visual pass, an agent judging every screen against its design document, from Daniel's word to the queue. Use when Daniel asks for a visual pass or names a coming Conventioner release.
---

# Run a visual pass

A visual pass is a small task of path `research`: a planner pictures Conventioner's screens on `origin/dev`, has them judged against its design document and reports what is wrong, and Daniel decides each finding.
The pass changes nothing; what Daniel says to fix becomes a queue proposal.

1. **Decide.** Daniel's own ask opens a pass, whatever has changed.
   A coming release opens one when it is no hotfix and a file that draws a screen changed since the last pass.
   A hotfix never opens one.
   The last pass is the newest `tasks/T*/visual-triage.md`, that of the highest task number, whose first line names its commit; with none, only Daniel's own ask opens one, and a release opens none.
   For what changed since, run `git -C <the project's repository> fetch`, then `git -C <the project's repository> diff --name-only <the last pass's commit> origin/dev -- front-end/`.
   Of the files it names, count those that draw a screen: all of them, less `front-end/e2e/`, `front-end/scripts/`, `front-end/src/__tests__/` and `front-end/src/dev/`, so a change of packages, build or styles counts as one.
   A back-end change alone opens none.
   With a pass still open and its list not yet sent, the ask or the release joins it: open nothing, and tell Daniel the commit that pass looks at, the one its worktree is at, and whether a screen changed after it, which this pass will not show.
   Tell Daniel in one line what you decided, and that no release waits for a pass.

2. **Open.** Run `team-open conventioner research research visual-pass-<YYYY-MM-DD> "Visual pass <YYYY-MM-DD>"`.
   Fill the plan's goal, "run the screens toolkit's `judge-screens` skill on `origin/dev` and write its report", and post its outline in the thread as for any task.
   The brief's paths to read are each past `visual-triage.md`: write them to a file (`mktemp`), one list item each by its full path, or one item saying that there is none.
   Exit 75 is handled as the `architecture-review` skill does: with no room, tell Daniel in `#coordinator` once, with its reason, and open the pass once there is room; for a held lock, or when it cannot tell yet whether a task fits, run it again.

3. **Launch.** Run `team-brief T<n> planner-research --set-file read=<file>`, then `team-worker T<n> planner <worktree> --toolkit screens -- "Read your brief at <path>"`, the path being what `team-brief` printed.

4. **Relay.** On the planner's `done` report, run `team-next T<n> --report <id>`, which prints the done `teamd` logged with its report and has no hand-off, then read the report.
   Write the question to a file (`mktemp`): a first line with how many findings there are, the commit the pass looked at and "answer each by number: fix, fine or later".
   Then one line each, `**<n>** - <what is wrong>, <screen>, <desktop or phone>`, for at most ten; never a Markdown ordered list, which Discord renumbers.
   Then how many more there are, and that "more", sent with or before their first answers, brings the next ten, and that the next pass lists the rest.
   Then how many are still `waiting` from an earlier pass, and what was not looked at: each missed state and unreached route by name, the rest as counts.
   Of the files no state drew, name each one that no earlier pass's report lists, and only count the others; an earlier pass's report is its task's `tasks/T<k>/scratch/report.md`.
   Send it with `team ask T<n> findings --file <file> --attach <picture>`, with an `--attach` for each finding sent, each picture straight from the pass's worktree, at the path the report gives.
   Ten is also the most pictures one Discord message holds.
   With it, write `tasks/T<n>/visual-triage.md`: a first line `Commit: <sha>`, then a table with a row for every finding of the report: number, state, size, part of the screen, what is wrong, the answer, and Daniel's reason when they give one.
   The answer is `waiting` for a finding sent and `not sent` for one past the tenth, which the next pass lists again if it still sees it.
   With no finding, ask nothing: write the file with its first line alone, so that the next pass knows the commit, say so in the thread with what was not looked at, and go to step 6.

5. **Answer.** Daniel answers per number; take each message of theirs on it with `team answer T<n> <subject> <message id>`, the subject that of the list the message answers: `findings`, `findings-2` and on.
   An answer counts only once `team answer` has taken it as Daniel's.
   Then put each answer in its row: `fix <queue id>` (the id added once the proposal below is made), `fine`, which no later pass raises, or `later`, which the next pass lists again if it still sees it.
   On "more", send the next ten as step 4 does, under the subject `findings-2` and on, and turn their rows to `waiting`.
   A list counts as answered once a message of Daniel's has answered any of its numbers.
   Its accepted fixes go into the queue then, without waiting for another list or for its other numbers, as one proposal, `conventioner-visual-fixes-<YYYY-MM-DD>` (`-2` and on for a later one that day), made with `team queue propose` and approved with `team queue approve <id> --by coordinator --reason "<T<n> and the ids of their answer messages>"`.
   The numbers Daniel left out stay `waiting`: name them once in the thread and open nothing for them, and the next pass counts them.
   The task stays open, and its pictures with it, until every list sent is answered in this sense, and step 6 then closes it.
   The approval covers only what those answers name as faults to fix: a finding Daniel did not answer stays out of the proposal.
   Its body has each finding's row, its box, its rule, the commit and the command that takes the picture again, in words that need no picture.
   A "fine" whose reason is a rule for every screen adds a line to that proposal asking for the rule in the design document.
   A later answer to a `waiting` or `later` row changes that row once it is read back as Daniel's: with the task open by `team answer`, as above, and with the task closed by `team word read <message id> --kind answer --task T<n>`.
   A later "fix" becomes a proposal of its own.
   Make it, then ask Daniel to write their word for it in #coordinator, since `--message` takes no message of a task's thread and none sent before the proposal's body was set, and approve it with `team queue approve <id> --message <that message's id>`.

6. **Close.** Write the pass's tokens (`team-tokens --task T<n>`) and minutes (`team-time --task T<n>`) at the end of `visual-triage.md`, then run `team-close T<n>`.

**No picture is ever copied into the team home.**
The pictures stay in the pass's worktree, under `.scratch/task/`, and go with it at the close; `visual-triage.md` and the queue item hold words only.
Discord keeps the pictures that were sent.
