---
name: memory-review
description: Run a project's memory review from opening to close. Use when team-sweep reports a memory review due.
---

# Run a memory review

A memory review is a task of path `memory-review`: a planner re-reads a project's due memories against the code and the records and writes each one's fate, and decides the project's waiting rules.
You apply its file with one command, and Daniel decides only the memories of their word.

1. **Open.** Run `team memory due <project>`, and go on only when it says `review due`.
   When its line says the oldest check is over 7 days late, the reviews run late: say so in the thread once the task is open, and while the interval between checks is 14 days (`limits` in `team memory due --json`), name there the fallback of Daniel's answer T1011 Q3, 30 days, and open the small task that sets it once they say so.
   Run `team-open <project> memory-review research memory-review-<YYYY-MM-DD> "Memory review <YYYY-MM-DD>"`, fill the plan's goal ("each due memory of <project> re-read and its fate written, per the memory-review brief"), and post its outline in the thread as for any task.
   Exit 75 is as for any open: tell Daniel once when the level has no room, and run it again for a lock.
   When several projects are due, open the team's own first, then the next as the level has room.
2. **Brief and launch.** Write the list to a file (`mktemp`): `team memory due <project> --list`.
   Note whether its third line says the standing text is due, and which files it names.
   Run `team-brief T<n> memory-review --set-file list=<file>`, then `team-worker T<n> planner <worktree> -- "Read your brief at <path>"`, the path being what `team-brief` printed.
3. **Apply.** On the planner's `done` report, run `team-next T<n> --report <id>`, then read the report.
   Run `team memory revise T<n> --file <worktree>/<task_dir>/memory-review/changes.tsv --dry-run`.
   A refusal names each wrong row by its line: relay the lines to the planner, and run it again on its next `done`; a row refused as `changed since it was read` is one the planner reads again, and an `already gone` in this first dry run names a memory that is not there, which goes back to the planner too.
   When the standing text was due and the report's "Standing text" lacks a file the list named, send the planner back for it too.
   When the dry run passes, run `changes.tsv` without `--dry-run`.
   Stopped part way, it finishes when run again.
   Post in the thread, at once and before anything else, each `unguarded:` line the passing dry run printed (a run finished after a stop does not print it again for a row already applied), with the report's line for that file, and each memory of Daniel's word the file retired at its own end, with the words relied on, as the report's "For Daniel" lists them.
   A file the report's "Not checked" names as one that could not be read at all is yours: say so in the thread, and mend its permissions or its encoding by hand, changing no word of it.
   Then dry-run each question's two files the same way, `.../daniel/Q<k>/changes.tsv` and `.../daniel/Q<k>-no/changes.tsv`: a row that only waits for Daniel's answer passes, and a refused line goes back to the planner before the ask.
4. **Ask.** When the report has questions for Daniel, write them to a file (`mktemp`): a first line asking them to decide by number, then the report's "For Daniel" questions as it has them.
   Put it with `team ask T<n> memory --file <file>`, and take each message of theirs on it with `team answer T<n> memory <message id>`.
   For each question, apply the file of their answer: `team memory revise T<n> --file <worktree>/<task_dir>/memory-review/daniel/Q<k>/changes.tsv` for a yes, and `.../daniel/Q<k>-no/changes.tsv` for a no, which records that they left the memory as it is.
   Post any `unguarded:` line that file's dry run or its apply printed, as in step 3.
   Any other answer, and a file refused because its memory's text changed or its `until` came while the question waited, is an edit you make to that memory by hand, in their words, its `word` naming their message; the next review reads it.
5. **Standing text.** Do this as soon as step 3 is done, whether or not an ask of step 4 is open.
   When the report's "Standing text" names lines of the project's `CLAUDE.md`, `AGENTS.md` or role prompts, open one small task of the project for them all, `team-open <project> small docs <slug> <title>`, its plan pointing at the report; the team home's `CLAUDE.md` lines go to the assistant in `#assistant`.
6. **Close.** Post the outcome in the thread: the report's counts in one line, each rule ticketed, and how many are still due (`team memory due <project>`).
   Run `team-close T<n>`: it archives the report and the changes file, where the next review reads the counts.
   A review that waits on Daniel's answer stays open, its asked memories off every list until it closes; the sweep asks for the project's next review meanwhile, which you open as any other.
