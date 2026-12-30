---
name: queue-audit
description: Run a queue audit, every item of the queue read in full and checked one by one, from opening to close. Use when team-sweep reports queue-audit-due, or when Daniel asks for a queue audit.
---

# Run a queue audit

A queue audit is a task of path `queue-audit`: a planner reads every item of the queue in full and gives each a verdict with its evidence.
It changes nothing: you apply its fixes, and Daniel answers its choices.
The weekly queue review is another thing, your own re-check of what each item waits for; when both are due, finish this audit's step 4 first, so that the review sorts a corrected queue.

1. **Open.** Run `team queue audit`.
   Go on when it says an audit is due, or when Daniel asked for one, whatever it says of the schedule.
   When it says one is open, open no second: tell Daniel how that one stands, if they asked.
   When they asked and the reset is less than two days off, say that another audit is due then.
   Run `team-open agent-team queue-audit research queue-audit-<YYYY-MM-DD> "Queue audit <YYYY-MM-DD>"`, fill the plan's goal ("every item of the queue read in full and given a verdict with its evidence, per the queue-audit brief"), and post its outline in the thread as for any task.
   Exit 75 is as for any open: tell Daniel once when there is no room or the week is at its reserve, and run it again once there is room, or at once for a lock.
2. **Brief and launch.** Run `team-brief T<n> queue-audit`, then `team-worker T<n> planner <worktree> -- "Read your brief at <path>"`, the path being what `team-brief` printed.
3. **Check.** On the planner's `done` report, run `team-next T<n> --report <id>`, then read the report.
   Run `team queue audit --check <worktree>/<task_dir>/queue-audit/rows.tsv --against <worktree>/<task_dir>/queue-audit/list.tsv`.
   When it exits 1, or its counts are not the report's, send the planner back with what it printed.
   On that `done`, start `team-tokens --task T<n>` in the background too: it takes a minute or more, and its figure opens the ask.
4. **Fix.** Take the report's "For the coordinator" in its order.
   Read each item again first, since the queue has moved: one that changed since the list was made, or whose evidence does not hold up, you leave, and note.
   Mend a wait, a fact, a priority or a size with `team queue amend`, and take up a stalled task as its own state asks.
   A fault in an opened item's record goes to the task that opened it, as a note to that task, never an amend.
   Fold an item another one holds into that one with `team queue amend <the other> --takes <every item it already takes, and this one>`, which replaces its list, once that one's body says what only this one said, and only while both are approved or neither is: else the fold is Daniel's.
   Where the other one is itself taken, fold into its carrier; `team queue amend` refuses an opened item, so a fold into one is Daniel's too, as is one of an item that itself takes others or is itself taken.
   Drop no item and close no task here, a done one included, since approved work is Daniel's to drop: when the report has a drop, a close or such a fold as yours, add it to their list as a question with its options, a recommendation and its consult, by the `consult` skill.
5. **Ask.** When Daniel's list holds a question, the report's, one you added at step 4 or one that an older audit still waits on, write it to a file (`mktemp`): first the item count, the faults new since the last audit and the whole figure of step 3's `team-tokens`, said as "up to the report" (wait for it; when it gave none, say so), then a line asking them to answer by number, then the report's "For Daniel" as it has it, then your own additions numbered on from it, one list and no second.
   When an older audit still waits on Daniel, those additions include each of its questions they have not answered and this report does not put, unless this audit's rows show that it no longer holds.
   Put it with `team ask T<n> queue-audit --file <file>`, and take each message of theirs on it with `team answer T<n> queue-audit <message id>`.
   Settle the older one once each of its open questions is in this ask, posted, or no longer holds by this audit's rows, also when none is left to ask and no ask goes out: say in that audit's thread which moved here and which no longer hold, and why, then run `team-close` on its task, so that each question waits in one place.
   Act on each answer: `team queue approve <id> --message <their message id>`, `team queue drop <id> --reason "<their word>, message <message id>"`, or `team queue amend`.
   Write what they keep into the item, so that the next audit does not ask again: add the line `Kept by Daniel on <date>, message <message id>: <their reason>` to its body, and give the whole body to `team queue amend <id> --body <file>`.
   For an opened item, which refuses an amend, that line goes as a note to the task that opened it.
   Close a task they say to drop with `team-close T<n> --drop <reason>`, the reason naming their message.
6. **Close.** Post the outcome in the thread: the items read and not read, the faults and how many are new since the last audit, what you fixed, what you left and why, and the task's final token figure, from `team-tokens --task T<n>`, run again in the background.
   With no question for Daniel, this post is the first to give them that figure.
   Post the same in one line in `#coordinator`, with `team post --coordinator --file <line>`, when Daniel asked for the audit.
   Run `team-close T<n>`: it archives the rows, which the next audit compares with; that audit reads them from this worktree while this task is open.
   When three audits in a row found few new faults, say so there and ask Daniel whether every week is still right.

A rerun after a crash is safe: the check reads files alone, and a fix already made reads as a changed item.
An audit that waits on Daniel's answer stays open; the sweep asks for the next one meanwhile, which you open as any other.
